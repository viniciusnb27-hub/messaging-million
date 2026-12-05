import { afterAll, beforeAll, beforeEach, describe, expect, it, vi } from "vitest";
import { z } from "zod";
const m = vi.hoisted(() => ({
  handler: null as null | ((r: Request) => Promise<Response>),
  user: vi.fn(),
  snapshot: vi.fn(),
  service: vi.fn(),
  agent: vi.fn(),
  apiConfig: vi.fn(),
  patients: vi.fn(),
  approved: vi.fn(),
}));
vi.mock("../../supabase/functions/_shared/mobmedical.ts", () => ({
  getMedicalConfigFromEnv: (base: string) => m.apiConfig(base),
  filterPatients: m.patients,
}));
vi.mock("../../supabase/functions/_shared/clinic-readiness.ts", () => ({
  approvedClinicProviderBaseUrl: m.approved,
}));
vi.mock("../../supabase/functions/_shared/request-security.ts", () => ({
  z,
  HttpError: class extends Error {
    constructor(
      readonly status: number,
      readonly code: string,
      message: string,
    ) {
      super(message);
    }
  },
  requireUser: m.user,
  requirePost: () => undefined,
  handlePreflight: () => null,
  createUserClient: () => ({ rpc: m.snapshot }),
  createServiceClient: m.service,
  readValidatedJson: async (r: Request, schema: z.ZodType) => schema.parse(await r.json()),
  jsonResponse: (_: Request, status: number, body: unknown) => Response.json(body, { status }),
  errorResponse: (_: Request, error: { status?: number; code?: string; name?: string }) =>
    Response.json(
      { ok: false, code: error.code ?? "invalid" },
      { status: error.status ?? (error.name === "ZodError" ? 400 : 500) },
    ),
}));
const empresa = "11111111-1111-4111-8111-111111111111";
const product = "22222222-2222-4222-8222-222222222222";
const agent = "33333333-3333-4333-8333-333333333333";
const snapshot = () => ({
  productId: product,
  config: {
    empresa_id: empresa,
    product_id: product,
    provider_key: "MOBIMEDICAL",
    enabled: true,
    default_agent_id: agent,
    base_url: "https://portal.mobimedical.com.br",
  },
});
const call = (page = 1) =>
  m.handler!(
    new Request("https://eva.invalid/read", {
      method: "POST",
      body: JSON.stringify({ empresa_id: empresa, page }),
    }),
  );
const providerPage = (results: unknown[], overrides: Record<string, unknown> = {}) => ({
  count: results.length,
  next: null,
  previous: null,
  results,
  ...overrides,
});
beforeAll(async () => {
  vi.stubGlobal("Deno", {
    serve: (handler: typeof m.handler) => {
      m.handler = handler;
    },
  });
  await import("../../supabase/functions/eva-clinic-patient-import-preview/index.ts");
});
afterAll(() => vi.unstubAllGlobals());
beforeEach(() => {
  vi.clearAllMocks();
  m.user.mockResolvedValue({ id: "admin" });
  m.snapshot.mockResolvedValue({ data: snapshot(), error: null });
  m.approved.mockReturnValue(true);
  m.agent.mockResolvedValue({ data: { id: agent }, error: null });
  m.apiConfig.mockImplementation((base: string) => ({ base, token: "synthetic-secret" }));
  const query: any = { select: () => query, eq: () => query, maybeSingle: m.agent };
  m.service.mockReturnValue({ from: () => query });
  m.patients.mockResolvedValue({
    ...providerPage([
      {
        id: 17,
        name: "Teste",
        cpf: "12345678901",
        notes: "clinical-secret",
        api_token: "bad-secret",
      },
    ]),
  });
});
describe("LSX patient preview runtime", () => {
  it("denies authentication before service or provider access", async () => {
    m.user.mockRejectedValue({ status: 401 });
    expect((await call()).status).toBe(401);
    expect(m.service).not.toHaveBeenCalled();
    expect(m.patients).not.toHaveBeenCalled();
  });
  it("denies administrative authorization before provider config", async () => {
    m.snapshot.mockResolvedValue({ data: null, error: {} });
    expect((await call()).status).toBe(403);
    expect(m.service).not.toHaveBeenCalled();
  });
  it.each([0, 21, 1.5])("rejects invalid page %s", async (page) => {
    expect((await call(page)).status).toBe(400);
    expect(m.patients).not.toHaveBeenCalled();
  });
  it("rejects mismatched product config before reading the provider secret", async () => {
    const value = snapshot();
    value.config.product_id = empresa;
    m.snapshot.mockResolvedValue({ data: value, error: null });
    expect((await call()).status).toBe(409);
    expect(m.service).not.toHaveBeenCalled();
  });
  it("rejects unapproved base before service access", async () => {
    m.approved.mockReturnValue(false);
    expect((await call()).status).toBe(409);
    expect(m.service).not.toHaveBeenCalled();
  });
  it("never reads the provider secret for a missing or wrong-scope agent", async () => {
    m.agent.mockResolvedValue({ data: null, error: null });
    expect((await call()).status).toBe(409);
    expect(m.apiConfig).not.toHaveBeenCalled();
    expect(m.patients).not.toHaveBeenCalled();
  });
  it("fails closed when the shared token is missing", async () => {
    m.apiConfig.mockImplementationOnce(() => {
      throw new Error("missing token");
    });
    const response = await call();
    expect(response.status).toBe(409);
    expect(await response.json()).toEqual({ ok: false, code: "provider_not_ready" });
    expect(m.patients).not.toHaveBeenCalled();
  });
  it("projects operational identity only and handles numeric provider IDs", async () => {
    const response = await call();
    const body = await response.json();
    expect(response.status).toBe(200);
    expect(body.patients[0]).toMatchObject({
      sourceIdentity: { id: "17", provider: "MOBIMEDICAL" },
      documentLast4: "8901",
      imported: false,
    });
    expect(body.patients[0].documentHash).toMatch(/^[a-f0-9]{64}$/);
    expect(JSON.stringify(body)).not.toMatch(
      /synthetic-secret|clinical-secret|bad-secret|12345678901/,
    );
    expect(body).toMatchObject({ externalEffects: false, providerRead: true });
    expect(m.patients).toHaveBeenCalledWith(
      { page: 1, page_size: 50 },
      expect.objectContaining({ base: "https://portal.mobimedical.com.br" }),
    );
  });
  it("reports provider pagination without following provider-controlled links", async () => {
    m.patients.mockResolvedValue({
      ...providerPage(
        Array.from({ length: 50 }, (_, id) => ({ id, name: "Teste", cpf: "12345678901" })),
        {
          count: 51,
          next: "https://portal.mobimedical.com.br/api/clinic/filter-patients/?page=2&page_size=50",
        },
      ),
    });
    const body = await (await call()).json();
    expect(body.truncated).toBe(true);
    expect(body.hasMore).toBe(true);
    expect(body.count).toBe(51);
    expect(body.patients).toHaveLength(50);
    expect(body.patients.every((p: any) => !p.ambiguous)).toBe(true);
    expect(m.patients).toHaveBeenCalledTimes(1);
  });
  it("keeps dependent rows as review-only without returning their CPF", async () => {
    m.patients.mockResolvedValue(
      providerPage([
        { id: 17, name: "Titular", cpf: "12345678901" },
        { id: 18, name: "Dependente", cpf: null, relationship: "dependent" },
        { id: 19, name: "Estrangeiro", cpf: "FOREIGN-PASSPORT-42" },
      ]),
    );
    const body = await (await call()).json();
    expect(body.patients).toHaveLength(3);
    expect(body.patients[1]).toMatchObject({
      sourceIdentity: { id: "18", provider: "MOBIMEDICAL" },
      ambiguous: true,
      reviewStatus: "REVIEW_REQUIRED",
      documentLast4: null,
      documentHash: null,
      imported: false,
    });
    expect(body.patients[2]).toMatchObject({
      sourceIdentity: { id: "19", provider: "MOBIMEDICAL" },
      ambiguous: true,
      reviewStatus: "REVIEW_REQUIRED",
      documentLast4: null,
      documentHash: null,
    });
    expect(JSON.stringify(body)).not.toMatch(/relationship|12345678901|cpf/i);
  });
  it.each([
    { data: [] },
    providerPage([{ id: 17, name: "Teste", cpf: "12345678901" }], {
      next: "https://attacker.invalid/page-2",
    }),
    providerPage(Array.from({ length: 51 }, () => ({ id: 17, name: "Teste", cpf: "12345678901" }))),
  ])("fails closed on unsupported provider data", async (raw) => {
    m.patients.mockResolvedValue(raw);
    expect((await call()).status).toBe(502);
  });
});
