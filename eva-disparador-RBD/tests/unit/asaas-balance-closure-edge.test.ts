import { afterAll, beforeAll, beforeEach, describe, expect, it, vi } from "vitest";
import { z } from "zod";

type Handler = (request: Request) => Promise<Response>;
const m = vi.hoisted(() => ({
  handler: null as Handler | null,
  user: vi.fn(),
  access: vi.fn(),
  serviceRpc: vi.fn(),
  mode: vi.fn(),
  fetch: vi.fn(),
  env: {} as Record<string, string>,
}));

vi.mock("../../supabase/functions/_shared/request-security.ts", () => ({
  HttpError: class extends Error {
    constructor(
      readonly status: number,
      readonly code: string,
      message: string,
    ) {
      super(message);
    }
  },
  createUserClient: () => ({ rpc: () => ({ maybeSingle: m.access }) }),
  createServiceClient: () => ({
    rpc: m.serviceRpc,
    from: () => ({ select: () => ({ eq: () => ({ maybeSingle: m.mode }) }) }),
  }),
  requireUser: m.user,
  requirePost: () => undefined,
  handlePreflight: () => null,
  readValidatedJson: async (request: Request, schema: { parse: (value: unknown) => unknown }) =>
    schema.parse(await request.json()),
  jsonResponse: (_request: Request, status: number, body: unknown) =>
    Response.json(body, { status }),
  errorResponse: (_request: Request, error: { status?: number; code?: string }) =>
    Response.json({ error: error.code ?? "internal_error" }, { status: error.status ?? 500 }),
  z,
}));

const empresaId = "11111111-1111-4111-8111-111111111111";
const connection = {
  empresaId,
  accountRef: "fixture-account",
  token: "fixture-webhook-token",
  enabled: true,
  environment: "production",
};
const invoke = (company = empresaId) =>
  m.handler!(
    new Request("https://unit.invalid", {
      method: "POST",
      body: JSON.stringify({ empresa_id: company }),
    }),
  );

beforeAll(async () => {
  vi.stubGlobal("Deno", {
    env: { get: (key: string) => m.env[key] },
    serve: (handler: Handler) => {
      m.handler = handler;
    },
  });
  vi.stubGlobal("fetch", m.fetch);
  await import("../../supabase/functions/asaas-balance-read/index.ts");
});
afterAll(() => vi.unstubAllGlobals());
beforeEach(() => {
  vi.clearAllMocks();
  m.env = {
    EVA_ASAAS_ENVIRONMENT: "production",
    EVA_ASAAS_WEBHOOK_CONNECTIONS: JSON.stringify([connection]),
  };
  m.user.mockResolvedValue({ id: "fixture-user" });
  m.access.mockResolvedValue({ data: { can_govern: true }, error: null });
  m.mode.mockResolvedValue({
    data: { gateway_provider: "asaas", gateway_mode: "live" },
    error: null,
  });
  m.serviceRpc.mockImplementation(async (name: string) => ({
    data: name === "eva_finance_asaas_runtime_secret" ? "fixture-server-only-key" : true,
    error: null,
  }));
  m.fetch.mockResolvedValue(Response.json({ balance: 123.45, confidential: "must-not-return" }));
});

describe("protected Asaas balance closure", () => {
  it("executes only a bounded no-redirect GET and returns a narrow balance DTO", async () => {
    const response = await invoke();
    expect(response.status).toBe(200);
    expect(await response.json()).toEqual({
      provider: "asaas",
      balanceCents: 12345,
      currency: "BRL",
      fetchedAt: expect.any(String),
      externalEffects: false,
    });
    expect(m.fetch).toHaveBeenCalledExactlyOnceWith(
      "https://api.asaas.com/v3/finance/balance",
      expect.objectContaining({
        method: "GET",
        redirect: "error",
        signal: expect.any(AbortSignal),
      }),
    );
    expect(m.fetch.mock.calls[0][1]).not.toHaveProperty("body");
  });
  it("denies a non-governor without reading credentials or calling the provider", async () => {
    m.access.mockResolvedValue({ data: { can_govern: false }, error: null });
    expect((await invoke()).status).toBe(403);
    expect(m.serviceRpc).not.toHaveBeenCalled();
    expect(m.fetch).not.toHaveBeenCalled();
  });
  it("denies the wrong company even when it has a live finance setting", async () => {
    expect((await invoke("22222222-2222-4222-8222-222222222222")).status).toBe(409);
    expect(m.fetch).not.toHaveBeenCalled();
    expect(
      m.serviceRpc.mock.calls.some(([name]) => name === "eva_finance_asaas_runtime_secret"),
    ).toBe(false);
  });
  it.each(["sandbox", "multiple", "disabled", "malformed"])(
    "fails closed for %s account mapping",
    async (kind) => {
      if (kind === "sandbox") m.env.EVA_ASAAS_ENVIRONMENT = "sandbox";
      if (kind === "multiple")
        m.env.EVA_ASAAS_WEBHOOK_CONNECTIONS = JSON.stringify([
          connection,
          {
            ...connection,
            empresaId: "22222222-2222-4222-8222-222222222222",
            accountRef: "other",
            token: "other-token",
          },
        ]);
      if (kind === "disabled")
        m.env.EVA_ASAAS_WEBHOOK_CONNECTIONS = JSON.stringify([{ ...connection, enabled: false }]);
      if (kind === "malformed") m.env.EVA_ASAAS_WEBHOOK_CONNECTIONS = "bad-json";
      expect((await invoke()).status).toBe(409);
      expect(m.fetch).not.toHaveBeenCalled();
    },
  );
  it("blocks rate-limited requests before provider transport", async () => {
    m.serviceRpc.mockResolvedValue({ data: false, error: null });
    expect((await invoke()).status).toBe(429);
    expect(m.fetch).not.toHaveBeenCalled();
  });
  it.each(["123.45", null, 1e20])("rejects invalid balance %s", async (balance) => {
    m.fetch.mockResolvedValue(Response.json({ balance }));
    expect((await invoke()).status).toBe(424);
  });
  it("does not leak credentials or provider errors on transport failure", async () => {
    m.fetch.mockRejectedValue(new Error("fixture-server-only-key"));
    const response = await invoke();
    expect(response.status).toBe(503);
    expect(await response.text()).not.toContain("fixture-server-only-key");
  });
});
