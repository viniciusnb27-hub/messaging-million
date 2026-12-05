import { hmacSha256 } from "./hmac.ts";
import { evaS2SCanonical, signEvaS2SRequest } from "./eva-s2s.ts";

function assertEquals(actual: unknown, expected: unknown, message = "") {
  const a = JSON.stringify(actual);
  const e = JSON.stringify(expected);
  if (a !== e) throw new Error(`${message} esperado ${e}, veio ${a}`);
}

async function assertRejects(fn: () => Promise<unknown>, message: string) {
  try {
    await fn();
  } catch {
    return;
  }
  throw new Error(`${message}: devia falhar`);
}

// Valores fictícios só para teste.
const SECRET = "t".repeat(40);
const PATH = "/functions/v1/super-gestor-telemedicine-lives";

Deno.test("assina o texto do contrato: POST, caminho, timestamp, nonce e corpo", async () => {
  const rawBody = JSON.stringify({ operation: "STATUS" });
  const nonce = "6f1c2a3b-4d5e-4f60-8a7b-9c0d1e2f3a4b";
  const headers = await signEvaS2SRequest({
    path: PATH,
    secret: SECRET,
    anonKey: "anon-de-teste",
    rawBody,
    nowMs: 1_790_000_000_000,
    nonce,
  });
  assertEquals(headers["x-yatta-timestamp"], "1790000000", "timestamp em segundos");
  assertEquals(headers["x-yatta-nonce"], nonce, "nonce");
  assertEquals(headers.apikey, "anon-de-teste", "apikey");
  assertEquals(headers.authorization, "Bearer anon-de-teste", "authorization");
  assertEquals(headers["content-type"], "application/json", "content-type");
  const canonical = ["POST", PATH, "1790000000", nonce, rawBody].join("\n");
  assertEquals(evaS2SCanonical({ path: PATH, timestamp: "1790000000", nonce, rawBody }), canonical);
  const expected = await hmacSha256(SECRET, new TextEncoder().encode(canonical));
  assertEquals(headers["x-yatta-signature"], expected, "assinatura");
  assertEquals(/^[0-9a-f]{64}$/.test(headers["x-yatta-signature"]), true, "64 hex");
});

Deno.test("cada chamada sai com nonce novo e o caminho muda a assinatura", async () => {
  const input = { path: PATH, secret: SECRET, anonKey: "anon", rawBody: "{}", nowMs: 1 };
  const first = await signEvaS2SRequest(input);
  const second = await signEvaS2SRequest(input);
  assertEquals(first["x-yatta-nonce"] === second["x-yatta-nonce"], false, "nonce novo");
  const other = await signEvaS2SRequest({
    ...input,
    path: "/functions/v1/super-gestor-messages",
    nonce: first["x-yatta-nonce"],
  });
  assertEquals(
    other["x-yatta-signature"] === first["x-yatta-signature"],
    false,
    "caminho assinado",
  );
});

Deno.test("recusa segredo curto, chave anon vazia, caminho estranho e corpo grande", async () => {
  const base = { path: PATH, secret: SECRET, anonKey: "anon", rawBody: "{}" };
  await assertRejects(() => signEvaS2SRequest({ ...base, secret: "curto" }), "segredo curto");
  await assertRejects(() => signEvaS2SRequest({ ...base, anonKey: " " }), "anon vazia");
  await assertRejects(() => signEvaS2SRequest({ ...base, path: "/outra/rota" }), "caminho");
  await assertRejects(
    () => signEvaS2SRequest({ ...base, rawBody: "x".repeat(16 * 1024 + 1) }),
    "corpo acima de 16 KB",
  );
});
