import { afterAll, beforeAll, beforeEach, describe, expect, it, vi } from "vitest";

type Handler = (request: Request) => Promise<Response>;
const m = vi.hoisted(() => ({ handler: null as Handler | null, rpc: vi.fn() }));

vi.mock("../../supabase/functions/_shared/request-security.ts", () => ({
  createServiceClient: () => ({ rpc: m.rpc }),
}));
vi.mock(
  "https://esm.sh/@noble/curves@2.0.1/secp256k1.js",
  async () => await import("./helpers/stark-noble-shim.ts"),
);

const token = "fixture-stark-webhook-token-0001";
const signature = "MEUCIQ".padEnd(96, "A");
const body = JSON.stringify({ event: { id: "1", subscription: "invoice" } });

const sha256 = async (value: string) =>
  Array.from(
    new Uint8Array(await crypto.subtle.digest("SHA-256", new TextEncoder().encode(value))),
    (byte) => byte.toString(16).padStart(2, "0"),
  ).join("");

const post = (init: { query?: string; headers?: HeadersInit; method?: string } = {}) =>
  new Request(
    `https://unit.invalid/eva-stark-webhook${init.query ?? `?conta=ws-1&token=${token}`}`,
    {
      method: init.method ?? "POST",
      headers: {
        "content-type": "application/json",
        "digital-signature": signature,
        ...init.headers,
      },
      body: init.method === "GET" ? undefined : body,
    },
  );

beforeAll(async () => {
  vi.stubGlobal("Deno", {
    env: { get: () => undefined },
    serve: (handler: Handler) => {
      m.handler = handler;
    },
  });
  await import("../../supabase/functions/eva-stark-webhook/index.ts");
});
afterAll(() => vi.unstubAllGlobals());
beforeEach(() => m.rpc.mockReset());

describe("eva-stark-webhook", () => {
  it("guarda o corpo e a assinatura, com o token de ?token= e sem gravá-lo", async () => {
    m.rpc.mockResolvedValue({ data: { accepted: true, duplicate: false }, error: null });
    const response = await m.handler?.(post());
    expect(response?.status).toBe(200);
    expect(m.rpc).toHaveBeenCalledTimes(1);
    const [name, args] = m.rpc.mock.calls[0] as [string, Record<string, unknown>];
    expect(name).toBe("eva_gateway_event_receive");
    expect(args).toMatchObject({
      p_provider_key: "stark",
      p_account_ref: "ws-1",
      p_token_sha256: await sha256(token),
      p_payload_sha256: await sha256(body),
    });
    const headers = args.p_request_headers as Record<string, string>;
    expect(headers["digital-signature"]).toBe(signature);
    expect(JSON.stringify(args)).not.toContain(token);
  });

  it("a URL com token não sobra em cabeçalho guardado, log nem resposta", async () => {
    const log = vi.spyOn(console, "log");
    const error = vi.spyOn(console, "error");
    m.rpc.mockResolvedValue({ data: { accepted: true, duplicate: false }, error: null });
    const response = await m.handler?.(
      post({
        headers: {
          "x-original-url": `/eva-stark-webhook?conta=ws-1&token=${token}`,
          referer: `https://unit.invalid/?token=${token}`,
        },
      }),
    );
    const [, args] = m.rpc.mock.calls[0] as [string, Record<string, unknown>];
    expect(JSON.stringify(args)).not.toContain(token);
    expect(await response?.text()).not.toContain(token);
    expect(JSON.stringify([...log.mock.calls, ...error.mock.calls])).not.toContain(token);
    log.mockRestore();
    error.mockRestore();
  });

  it("sem assinatura, ou com formato errado, nem chega ao banco", async () => {
    expect((await m.handler?.(post({ headers: { "digital-signature": "" } })))?.status).toBe(404);
    expect((await m.handler?.(post({ headers: { "digital-signature": "@@" } })))?.status).toBe(404);
    expect(m.rpc).not.toHaveBeenCalled();
  });

  it("só POST", async () => {
    expect((await m.handler?.(post({ method: "GET" })))?.status).toBe(404);
    expect(m.rpc).not.toHaveBeenCalled();
  });

  it("flag desligada responde 404, e token errado 401, sem ecoar nada", async () => {
    m.rpc.mockResolvedValueOnce({ data: { accepted: false, reason: "disabled" }, error: null });
    expect((await m.handler?.(post()))?.status).toBe(404);
    m.rpc.mockResolvedValueOnce({ data: { accepted: false, reason: "unauthorized" }, error: null });
    const refused = await m.handler?.(post());
    expect(refused?.status).toBe(401);
    expect(await refused?.text()).not.toContain(token);
  });

  it("cabeçalho de token forjado não vale: só o da URL", async () => {
    m.rpc.mockResolvedValue({ data: { accepted: false, reason: "unauthorized" }, error: null });
    await m.handler?.(post({ query: "?conta=ws-1", headers: { "x-eva-stark-token": token } }));
    const [, args] = m.rpc.mock.calls[0] as [string, Record<string, unknown>];
    expect(args.p_token_sha256).toBeNull();
  });
});
