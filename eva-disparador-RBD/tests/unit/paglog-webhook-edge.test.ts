import { afterAll, beforeAll, beforeEach, describe, expect, it, vi } from "vitest";

type Handler = (request: Request) => Promise<Response>;
const m = vi.hoisted(() => ({ handler: null as Handler | null, rpc: vi.fn() }));

vi.mock("../../supabase/functions/_shared/request-security.ts", () => ({
  createServiceClient: () => ({ rpc: m.rpc }),
}));

const token = "fixture-paglog-webhook-token-0001";
const body = JSON.stringify({ id: "evt_0001", type: "PAYMENT_CONFIRMED", chargeId: "ch_1" });

const sha256 = async (value: string) =>
  Array.from(
    new Uint8Array(await crypto.subtle.digest("SHA-256", new TextEncoder().encode(value))),
    (byte) => byte.toString(16).padStart(2, "0"),
  ).join("");

const post = (
  init: { query?: string; headers?: HeadersInit; body?: string; method?: string } = {},
) =>
  new Request(`https://unit.invalid/eva-paglog-webhook${init.query ?? "?conta=acc-paglog-1"}`, {
    method: init.method ?? "POST",
    headers: { "content-type": "application/json", "x-eva-paglog-token": token, ...init.headers },
    body: init.method === "GET" ? undefined : (init.body ?? body),
  });

beforeAll(async () => {
  vi.stubGlobal("Deno", {
    env: { get: () => undefined },
    serve: (handler: Handler) => {
      m.handler = handler;
    },
  });
  await import("../../supabase/functions/eva-paglog-webhook/index.ts");
});
afterAll(() => vi.unstubAllGlobals());
beforeEach(() => m.rpc.mockReset());

describe("eva-paglog-webhook", () => {
  it("responde 404 com a flag desligada (decisão do banco) e não ecoa o corpo", async () => {
    m.rpc.mockResolvedValue({ data: { accepted: false, reason: "disabled" }, error: null });
    const response = await m.handler!(post());
    expect(response.status).toBe(404);
    const text = await response.text();
    expect(text).not.toContain("evt_0001");
    expect(text).not.toContain(token);
  });

  it("guarda o corpo exato e cabeçalhos sem credencial, nunca o token em claro", async () => {
    m.rpc.mockResolvedValue({ data: { accepted: true, duplicate: false }, error: null });
    const response = await m.handler!(
      post({
        headers: {
          "x-provider-signature": "fixture-signature",
          authorization: "Bearer fixture-authorization",
          cookie: "fixture-cookie=1",
          "x-forwarded-for": "203.0.113.10",
        },
      }),
    );
    expect(response.status).toBe(200);
    expect(m.rpc).toHaveBeenCalledWith("eva_gateway_event_receive", {
      p_provider_key: "paglog",
      p_account_ref: "acc-paglog-1",
      p_token_sha256: await sha256(token),
      p_payload_sha256: await sha256(body),
      p_raw_body_base64: btoa(body),
      p_request_headers: {
        "content-type": "application/json",
        "x-provider-signature": "fixture-signature",
      },
    });
    const sent = JSON.stringify(m.rpc.mock.calls);
    for (const secret of [token, "fixture-authorization", "fixture-cookie", "203.0.113.10"]) {
      expect(sent).not.toContain(secret);
    }
  });

  it("guarda corpo de formato desconhecido: id e tipo só valem depois de verifyWebhook", async () => {
    m.rpc.mockResolvedValue({ data: { accepted: true, duplicate: false }, error: null });
    const unknownFormat = "formato=que&ainda=nao&conhecemos";
    expect((await m.handler!(post({ body: unknownFormat }))).status).toBe(200);
    expect(m.rpc.mock.calls[0][1]).toMatchObject({ p_raw_body_base64: btoa(unknownFormat) });
  });

  it("não escreve nada em log", async () => {
    const spies = (["log", "info", "warn", "error"] as const).map((level) =>
      vi.spyOn(console, level).mockImplementation(() => undefined),
    );
    m.rpc.mockResolvedValue({ data: { accepted: true, duplicate: false }, error: null });
    await m.handler!(post());
    m.rpc.mockResolvedValue({ data: null, error: { message: "boom" } });
    await m.handler!(post());
    for (const spy of spies) {
      expect(spy).not.toHaveBeenCalled();
      spy.mockRestore();
    }
  });

  it("corpo recusado pelo banco responde 400", async () => {
    m.rpc.mockResolvedValue({ data: { accepted: false, reason: "invalid" }, error: null });
    expect((await m.handler!(post())).status).toBe(400);
  });

  it("evento repetido volta como duplicado", async () => {
    m.rpc.mockResolvedValue({ data: { accepted: true, duplicate: true }, error: null });
    const response = await m.handler!(post());
    expect(await response.json()).toEqual({ received: true, duplicate: true });
  });

  it("token errado com a flag ligada responde 401", async () => {
    m.rpc.mockResolvedValue({ data: { accepted: false, reason: "unauthorized" }, error: null });
    expect((await m.handler!(post())).status).toBe(401);
  });

  it("sem conta, método errado ou corpo grande responde 404 sem chamar o banco", async () => {
    expect((await m.handler!(post({ query: "" }))).status).toBe(404);
    expect((await m.handler!(post({ method: "GET" }))).status).toBe(404);
    expect((await m.handler!(post({ body: "x".repeat(70 * 1024) }))).status).toBe(404);
    expect(m.rpc).not.toHaveBeenCalled();
  });

  it("falha do banco responde 503", async () => {
    m.rpc.mockResolvedValue({ data: null, error: { message: "boom" } });
    expect((await m.handler!(post())).status).toBe(503);
  });
});
