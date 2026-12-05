// @vitest-environment node
import { createHmac } from "node:crypto";
import { afterEach, beforeAll, describe, expect, it, vi } from "vitest";

class HttpError extends Error {
  constructor(
    readonly status: number,
    readonly code: string,
    message: string,
  ) {
    super(message);
  }
}
vi.mock("../../supabase/functions/_shared/request-security.ts", () => ({
  HttpError,
  fetchWithTimeout: vi.fn(),
}));

const rawSecret = Buffer.from("fixture-salvy-webhook-secret-32bytes!!");
const secret = `whsec_${rawSecret.toString("base64")}`;
let configured: string | undefined = secret;
let verify: (request: Request, rawBody: string) => Promise<void>;

beforeAll(async () => {
  vi.stubGlobal("Deno", {
    env: { get: (name: string) => (name === "SALVY_WEBHOOK_SECRET" ? configured : undefined) },
  });
  ({ verifySalvyWebhook: verify } = await import("../../supabase/functions/_shared/salvy.ts"));
});
afterEach(() => {
  configured = secret;
});

const body = '{"type":"virtual-phone-account.sms-received","data":{"id":"fixture"}}';
const now = () => Math.floor(Date.now() / 1000);
function sign(id: string, timestamp: number, payload: string, key = rawSecret) {
  return createHmac("sha256", key).update(`${id}.${timestamp}.${payload}`).digest("base64");
}
function request(headers: Record<string, string>) {
  return new Request("https://unit.invalid/salvy-webhook", { method: "POST", headers, body });
}
const valid = (timestamp = now(), id = "msg_fixture") => ({
  "svix-id": id,
  "svix-timestamp": String(timestamp),
  "svix-signature": `v1,${sign(id, timestamp, body)}`,
});

async function rejection(promise: Promise<void>) {
  try {
    await promise;
  } catch (error) {
    return error as HttpError;
  }
  throw new Error("expected rejection");
}

describe("Salvy webhook: assinatura Svix", () => {
  it("aceita assinatura válida, inclusive entre várias assinaturas (rotação)", async () => {
    await expect(verify(request(valid()), body)).resolves.toBeUndefined();
    const headers = valid();
    headers["svix-signature"] = `v1,AAAA ${headers["svix-signature"]}`;
    await expect(verify(request(headers), body)).resolves.toBeUndefined();
  });

  it("recusa com 401 assinatura errada, corpo alterado ou cabeçalho ausente", async () => {
    const wrongKey = valid();
    const t = Number(wrongKey["svix-timestamp"]);
    wrongKey["svix-signature"] = `v1,${sign("msg_fixture", t, body, Buffer.from("outra-chave"))}`;
    expect((await rejection(verify(request(wrongKey), body))).status).toBe(401);
    expect((await rejection(verify(request(valid()), `${body} `))).code).toBe(
      "invalid_webhook_signature",
    );
    for (const missing of ["svix-id", "svix-timestamp", "svix-signature"]) {
      const headers: Record<string, string> = valid();
      delete headers[missing];
      expect((await rejection(verify(request(headers), body))).status).toBe(401);
    }
  });

  it("recusa evento velho ou do futuro (mais de 5 minutos) mesmo bem assinado", async () => {
    expect((await rejection(verify(request(valid(now() - 301)), body))).code).toBe("stale_webhook");
    expect((await rejection(verify(request(valid(now() + 301)), body))).code).toBe("stale_webhook");
  });

  it("sem segredo configurado responde 503 e não aceita nada", async () => {
    configured = undefined;
    expect((await rejection(verify(request(valid()), body))).status).toBe(503);
  });
});
