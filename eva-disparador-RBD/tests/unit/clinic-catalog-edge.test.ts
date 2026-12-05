import { beforeAll, beforeEach, afterAll, describe, expect, it, vi } from "vitest";
import { z } from "zod";
type CatalogHandler = (request: Request) => Promise<Response>;
type Query = {
  select: () => Query;
  eq: (field: string, value: unknown) => Query;
  maybeSingle: () => Promise<{ data: Record<string, unknown> | null; error: unknown }>;
};
const m = vi.hoisted(() => ({
  handler: null as CatalogHandler | null,
  rpc: vi.fn(),
  from: vi.fn(),
  user: vi.fn(),
  catalog: vi.fn(),
}));
vi.mock("../../supabase/functions/_shared/mobmedical.ts", () => ({
  getMedicalConfigFromEnv: (base: string) => ({ base, token: "synthetic-token" }),
  listSpecialties: m.catalog,
  listBusinessDays: m.catalog,
  listAvailableTimes: m.catalog,
  listDoctors: m.catalog,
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
  createServiceClient: () => ({ from: m.from }),
  createUserClient: () => ({ rpc: m.rpc, from: m.from }),
  handlePreflight: () => null,
  requirePost: () => undefined,
  requireUser: m.user,
  readValidatedJson: async (r: Request, s: { parse: (value: unknown) => unknown }) =>
    s.parse(await r.json()),
  jsonResponse: (_: Request, status: number, body: unknown) => Response.json(body, { status }),
  errorResponse: (_: Request, e: { status?: number; code?: string }) =>
    Response.json({ ok: false, error: e.code }, { status: e.status ?? 500 }),
  z,
}));
const ids = {
  empresa_id: "11111111-1111-4111-8111-111111111111",
  product_id: "22222222-2222-4222-8222-222222222222",
  beneficiary_client_id: "33333333-3333-4333-8333-333333333333",
};
const call = (body: Record<string, unknown>) =>
  m.handler!(new Request("https://unit.invalid", { method: "POST", body: JSON.stringify(body) }));
beforeAll(async () => {
  vi.stubGlobal("Deno", {
    serve: (h: CatalogHandler) => {
      m.handler = h;
    },
  });
  vi.stubGlobal(
    "fetch",
    vi.fn(() => {
      throw new Error("NETWORK_FORBIDDEN");
    }),
  );
  await import("../../supabase/functions/eva-clinic-catalog/index.ts");
});
afterAll(() => vi.unstubAllGlobals());
beforeEach(async () => {
  vi.clearAllMocks();
  // A lista ao vivo fica alguns minutos em cache por instância; cada teste começa limpo.
  (await import("../../supabase/functions/_shared/clinic-catalog.ts")).liveSpecialtiesCache.clear();
  m.user.mockResolvedValue({ id: "user" });
  m.rpc.mockResolvedValue({
    data: {
      empresaId: ids.empresa_id,
      productId: ids.product_id,
      beneficiaryClientId: ids.beneficiary_client_id,
    },
    error: null,
  });
  m.from.mockImplementation((table: string) => {
    const q: Query = {
      select: () => q,
      eq: () => q,
      maybeSingle: async () =>
        table === "agents"
          ? { data: { id: "agent" }, error: null }
          : {
              data: {
                provider_key: "MOBIMEDICAL",
                enabled: true,
                default_agent_id: "agent",
                base_url: "https://portal.mobimedical.com.br",
              },
              error: null,
            },
    };
    return q;
  });
  m.catalog.mockResolvedValue([{ id: 1, name: "Clínica", secret: "redact" }]);
});
describe("eva-clinic-catalog HTTP edge", () => {
  it("denies unauthenticated requests", async () => {
    m.user.mockRejectedValueOnce(Object.assign(new Error(), { status: 401, code: "unauthorized" }));
    expect((await call({ ...ids, action: "specialties" })).status).toBe(401);
  });
  it("denies foreign beneficiary scope and does not call provider", async () => {
    m.rpc.mockResolvedValueOnce({
      data: {
        empresaId: ids.empresa_id,
        productId: ids.product_id,
        beneficiaryClientId: "44444444-4444-4444-8444-444444444444",
      },
      error: null,
    });
    expect((await call({ ...ids, action: "specialties" })).status).toBe(403);
    expect(m.catalog).not.toHaveBeenCalled();
  });
  it("denies divergent company and product scopes before config or provider access", async () => {
    for (const field of ["empresa_id", "product_id"] as const) {
      m.rpc.mockResolvedValueOnce({
        data: {
          empresaId: ids.empresa_id,
          productId: ids.product_id,
          beneficiaryClientId: ids.beneficiary_client_id,
        },
        error: null,
      });
      expect(
        (
          await call({
            ...ids,
            [field]: "44444444-4444-4444-8444-444444444444",
            action: "specialties",
          })
        ).status,
      ).toBe(403);
    }
    expect(m.from).not.toHaveBeenCalled();
  });
  it("denies snapshot RPC errors before reading provider configuration", async () => {
    m.rpc.mockResolvedValueOnce({ data: null, error: { message: "secret database detail" } });
    expect((await call({ ...ids, action: "specialties" })).status).toBe(403);
    expect(m.from).not.toHaveBeenCalled();
  });
  it("fails closed for disabled config", async () => {
    m.from.mockImplementation(() => {
      const q: Query = {
        select: () => q,
        eq: () => q,
        maybeSingle: async () => ({
          data: {
            provider_key: "MOBIMEDICAL",
            enabled: false,
            default_agent_id: "agent",
            base_url: "https://portal.mobimedical.com.br",
          },
          error: null,
        }),
      };
      return q;
    });
    expect((await call({ ...ids, action: "specialties" })).status).toBe(409);
    expect(m.catalog).not.toHaveBeenCalled();
  });
  it("fails closed when the agent is absent or the service lookup errors", async () => {
    const original = m.from.getMockImplementation()!;
    m.from.mockImplementation((table: string) => {
      if (table !== "agents") return original(table);
      const q: Query = {
        select: () => q,
        eq: () => q,
        maybeSingle: async () => ({ data: null, error: null }),
      };
      return q;
    });
    expect((await call({ ...ids, action: "specialties" })).status).toBe(409);
    expect(m.from).toHaveBeenCalledWith("agents");
    m.from.mockImplementation((table: string) => {
      if (table !== "agents") return original(table);
      const q: Query = {
        select: () => q,
        eq: () => q,
        maybeSingle: async () => ({ data: null, error: { message: "secret db error" } }),
      };
      return q;
    });
    expect((await call({ ...ids, action: "specialties" })).status).toBe(409);
    expect(m.catalog).not.toHaveBeenCalled();
  });
  it("asserts company and agent ids in the service lookup", async () => {
    const original = m.from.getMockImplementation()!;
    const eq = vi.fn((): Query => q);
    const q: Query = {
      select: () => q,
      eq,
      maybeSingle: async () => ({ data: { id: "agent" }, error: null }),
    };
    m.from.mockImplementation((table: string) => (table === "agents" ? q : original(table)));
    expect((await call({ ...ids, action: "specialties" })).status).toBe(200);
    expect(eq).toHaveBeenCalledWith("empresa_id", ids.empresa_id);
    expect(eq).toHaveBeenCalledWith("id", "agent");
  });
  it("sanitizes provider failures and never reaches network", async () => {
    m.catalog.mockRejectedValueOnce(new Error("token=secret"));
    const response = await call({ ...ids, action: "specialties" });
    const body = await response.json();
    expect(response.status).toBe(503);
    expect(body).toEqual({ ok: false, error: "clinic_catalog_unavailable" });
    expect(JSON.stringify(body)).not.toContain("secret");
  });
  it("returns minimum DTO and hides provider fields", async () => {
    const r = await call({ ...ids, action: "specialties" });
    const body = await r.json();
    expect(body).toEqual({
      ok: true,
      action: "specialties",
      result: [
        {
          id: 1,
          name: "Clínica",
          priceRule: "ESPECIALISTA",
          nonSubscriberCents: 14990,
          subscriberCents: 9990,
        },
      ],
      externalEffects: false,
    });
    expect(JSON.stringify(body)).not.toContain("secret");
  });
});
