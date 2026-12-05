import {
  CONTRACT_LINK_SECONDS,
  type FamilyPortalClient,
  handleFamilyPortalAction,
  isFamilyPortalAction,
  safeAccessUrl,
} from "./family-portal.ts";

// Dados fictícios só para os testes.
const TOKEN_HASH = "a1".repeat(32);
const CONTRACT = "00000000-0000-4000-8112-000000000da1";
const MEMBER = "00000000-0000-4000-8112-000000000fa3";

function assertEquals(actual: unknown, expected: unknown, label = "value") {
  const a = JSON.stringify(actual);
  const e = JSON.stringify(expected);
  if (a !== e) throw new Error(`${label}: expected ${e}, received ${a}.`);
}

async function assertRejects(fn: () => Promise<unknown>, pattern: RegExp, label: string) {
  try {
    await fn();
  } catch (error) {
    const message = error instanceof Error ? error.message : String(error);
    if (!pattern.test(message)) throw new Error(`${label}: unexpected error "${message}".`);
    return;
  }
  throw new Error(`${label}: expected rejection.`);
}

interface Call {
  fn: string;
  args: Record<string, unknown>;
}

function fakeClient(
  rpcResult: (fn: string) => { data: unknown; error: { message?: string } | null },
  signed: { data: { signedUrl: string } | null; error: unknown } = {
    data: { signedUrl: "https://storage.exemplo.test/assinado?token=x" },
    error: null,
  },
) {
  const calls: Call[] = [];
  const signedCalls: Array<{ bucket: string; path: string; seconds: number; download?: unknown }> =
    [];
  const client: FamilyPortalClient = {
    rpc(fn, args) {
      calls.push({ fn, args });
      return Promise.resolve(rpcResult(fn));
    },
    storage: {
      from(bucket) {
        return {
          createSignedUrl(path, seconds, options) {
            signedCalls.push({ bucket, path, seconds, download: options?.download });
            return Promise.resolve(signed);
          },
        };
      },
    },
  };
  return { client, calls, signedCalls };
}

const noDecrypt = () => Promise.reject(new Error("não usado"));

Deno.test("portal: reconhece só as três ações da família", () => {
  assertEquals(isFamilyPortalAction("portal"), true, "portal");
  assertEquals(isFamilyPortalAction("portal-document"), true, "document");
  assertEquals(isFamilyPortalAction("portal-telemedicine"), true, "telemedicine");
  assertEquals(isFamilyPortalAction("list"), false, "list");
  assertEquals(isFamilyPortalAction("portal-admin"), false, "outra");
});

Deno.test("portal: visão geral vai ao banco só com o hash do token", async () => {
  const { client, calls } = fakeClient(() => ({ data: { plans: [] }, error: null }));
  const result = await handleFamilyPortalAction(
    "portal",
    { token: "token-cru-nao-vai-ao-banco" },
    { client, tokenHash: TOKEN_HASH, ipHash: "ip", userAgentHash: "ua", decrypt: noDecrypt },
  );
  assertEquals(result, { plans: [] }, "resultado");
  assertEquals(calls.length, 1, "uma chamada");
  assertEquals(calls[0]?.fn, "family_portal_overview", "função");
  assertEquals(
    calls[0]?.args,
    { p_token_hash: TOKEN_HASH, p_request_ip_hash: "ip", p_user_agent_hash: "ua" },
    "argumentos",
  );
});

Deno.test("portal: erro do banco (sessão vencida) chega como mensagem simples", async () => {
  const { client } = fakeClient(() => ({
    data: null,
    error: { message: "Sessão expirada ou inválida." },
  }));
  await assertRejects(
    () =>
      handleFamilyPortalAction("portal", {}, { client, tokenHash: TOKEN_HASH, decrypt: noDecrypt }),
    /Sessão expirada/,
    "sessão",
  );
});

Deno.test("portal: PDF do contrato vira link assinado curto", async () => {
  const { client, calls, signedCalls } = fakeClient(() => ({
    data: {
      bucket: "contract-documents",
      objectPath: "org/contrato/termo.pdf",
      fileName: "termo.pdf",
    },
    error: null,
  }));
  const result = await handleFamilyPortalAction(
    "portal-document",
    { contractId: CONTRACT },
    { client, tokenHash: TOKEN_HASH, decrypt: noDecrypt },
  );
  assertEquals(calls[0]?.fn, "family_portal_contract_document", "função");
  assertEquals(calls[0]?.args.p_contract_id, CONTRACT, "contrato");
  assertEquals(
    signedCalls,
    [
      {
        bucket: "contract-documents",
        path: "org/contrato/termo.pdf",
        seconds: CONTRACT_LINK_SECONDS,
        download: "termo.pdf",
      },
    ],
    "link assinado",
  );
  assertEquals(CONTRACT_LINK_SECONDS <= 300, true, "link curto");
  assertEquals(
    result,
    {
      url: "https://storage.exemplo.test/assinado?token=x",
      fileName: "termo.pdf",
      expiresInSeconds: CONTRACT_LINK_SECONDS,
    },
    "resposta",
  );
});

Deno.test("portal: contrato com id inválido nem chega ao banco", async () => {
  const { client, calls } = fakeClient(() => ({ data: {}, error: null }));
  await assertRejects(
    () =>
      handleFamilyPortalAction(
        "portal-document",
        { contractId: "../../outra-empresa" },
        { client, tokenHash: TOKEN_HASH, decrypt: noDecrypt },
      ),
    /Documento não encontrado/,
    "id inválido",
  );
  assertEquals(calls.length, 0, "sem chamada");
});

Deno.test("portal: bucket diferente do de contratos é recusado", async () => {
  const { client, signedCalls } = fakeClient(() => ({
    data: { bucket: "outro-bucket", objectPath: "x/y.pdf" },
    error: null,
  }));
  await assertRejects(
    () =>
      handleFamilyPortalAction(
        "portal-document",
        { contractId: CONTRACT },
        { client, tokenHash: TOKEN_HASH, decrypt: noDecrypt },
      ),
    /Documento não encontrado/,
    "bucket",
  );
  assertEquals(signedCalls.length, 0, "sem link");
});

Deno.test("portal: telemedicina decifra o link e só aceita https", async () => {
  const { client, calls } = fakeClient(() => ({
    data: { status: "ACTIVE", accessCiphertext: "v1.cifrado" },
    error: null,
  }));
  const result = await handleFamilyPortalAction(
    "portal-telemedicine",
    { memberId: MEMBER },
    {
      client,
      tokenHash: TOKEN_HASH,
      decrypt: (ciphertext) =>
        Promise.resolve(
          ciphertext === "v1.cifrado" ? { url: "https://tele.exemplo.test/primeiro-acesso" } : {},
        ),
    },
  );
  assertEquals(calls[0]?.fn, "family_portal_telemedicine_access", "função");
  assertEquals(calls[0]?.args.p_member_id, MEMBER, "beneficiário");
  assertEquals(result, { url: "https://tele.exemplo.test/primeiro-acesso" }, "link");

  const bad = fakeClient(() => ({
    data: { status: "ACTIVE", accessCiphertext: "v1.cifrado" },
    error: null,
  }));
  await assertRejects(
    () =>
      handleFamilyPortalAction(
        "portal-telemedicine",
        { memberId: MEMBER },
        {
          client: bad.client,
          tokenHash: TOKEN_HASH,
          decrypt: () => Promise.resolve({ url: "javascript:alert(1)" }),
        },
      ),
    /telemedicina indisponível/,
    "link inseguro",
  );
});

Deno.test("portal: falha ao decifrar não expõe detalhe", async () => {
  const { client } = fakeClient(() => ({
    data: { status: "ACTIVE", accessCiphertext: "formato-desconhecido" },
    error: null,
  }));
  await assertRejects(
    () =>
      handleFamilyPortalAction(
        "portal-telemedicine",
        { memberId: MEMBER },
        { client, tokenHash: TOKEN_HASH, decrypt: () => Promise.reject(new Error("chave errada")) },
      ),
    /^Acesso à telemedicina indisponível no momento\.$/,
    "decifrar",
  );
});

Deno.test("portal: endereço seguro do link de acesso", () => {
  assertEquals(safeAccessUrl("https://a.test/x"), "https://a.test/x", "https");
  assertEquals(safeAccessUrl("http://localhost:8787/mock"), "http://localhost:8787/mock", "local");
  assertEquals(safeAccessUrl("http://site.test/x"), null, "http externo");
  assertEquals(safeAccessUrl("javascript:alert(1)"), null, "script");
  assertEquals(safeAccessUrl(""), null, "vazio");
  assertEquals(safeAccessUrl(42), null, "número");
});
