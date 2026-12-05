import { afterAll, beforeAll, beforeEach, describe, expect, it, vi } from "vitest";
import { z } from "zod";
const m = vi.hoisted(() => ({
  handler: null as null | ((r: Request) => Promise<Response>),
  user: vi.fn(),
  rpc: vi.fn(),
  userRpc: vi.fn(),
  service: vi.fn(),
  config: vi.fn(),
  fetch: vi.fn(),
  env: new Map<string, string>(),
  status: "READY_TO_PROVISION",
  claimOutcome: "CLAIMED",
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
  requirePost: (r: Request) => {
    if (r.method !== "POST") throw { status: 405 };
  },
  handlePreflight: () => null,
  createUserClient: () => ({ rpc: m.userRpc }),
  createServiceClient: m.service,
  readValidatedJson: async (r: Request, s: z.ZodType) => s.parse(await r.json()),
  jsonResponse: (_: Request, status: number, body: unknown) => Response.json(body, { status }),
  errorResponse: (_: Request, e: { status?: number; name?: string }) =>
    Response.json({ ok: false }, { status: e.status ?? (e.name === "ZodError" ? 400 : 500) }),
}));
const company = "11111111-1111-4111-8111-111111111111",
  product = "22222222-2222-4222-8222-222222222222",
  agent = "33333333-3333-4333-8333-333333333333",
  onboarding = "44444444-4444-4444-8444-444444444444",
  actor = "55555555-5555-4555-8555-555555555555";
const absent = { count: 0, next: null, previous: null, results: [] };
const found = {
  count: 1,
  next: null,
  previous: null,
  results: [{ id: 7, cpf: "52998224725", status: "ACTIVE", is_holder: true }],
};
const call = (action = "provision", extra = {}) =>
  m.handler!(
    new Request("https://eva.invalid/onboarding", {
      method: "POST",
      body: JSON.stringify({
        action,
        onboarding_id: onboarding,
        acknowledge_provider_effect: true,
        ...extra,
      }),
    }),
  );
const methods = () => m.fetch.mock.calls.map((call) => call[1].method);
const calls = (suffix: string) => m.rpc.mock.calls.filter((call) => call[0].endsWith(suffix));
beforeAll(async () => {
  vi.stubGlobal("Deno", {
    serve: (handler: typeof m.handler) => {
      m.handler = handler;
    },
    env: { get: (name: string) => m.env.get(name) },
  });
  vi.stubGlobal("fetch", m.fetch);
  await import("../../supabase/functions/eva-clinic-patient-onboarding/index.ts");
});
afterAll(() => vi.unstubAllGlobals());
beforeEach(() => {
  vi.clearAllMocks();
  m.env.clear();
  m.env.set("EVA_CLINIC_REAL_EFFECTS", "1");
  m.env.set("EVA_CLINIC_NATIVE_ENROLLMENT_ENABLED", "true");
  m.env.set("MEDICAL_API_TOKEN", "fixture-only");
  m.status = "READY_TO_PROVISION";
  m.claimOutcome = "CLAIMED";
  m.user.mockResolvedValue({ id: actor });
  m.userRpc.mockResolvedValue({ data: { contexts: [], externalEffects: false } });
  m.config.mockResolvedValue({ data: { base_url: "https://portal.mobimedical.com.br" } });
  const query = { select: () => query, eq: () => query, maybeSingle: m.config };
  m.service.mockReturnValue({ rpc: m.rpc, from: () => query });
  m.rpc.mockImplementation(async (name: string, args: Record<string, unknown>) => {
    if (name.endsWith("_reconcile_context"))
      return {
        data: {
          outcome: "GET_RECONCILE_ONLY",
          status: m.status,
          onboardingId: onboarding,
          empresaId: company,
          productId: product,
          clientId: "client",
          defaultAgentId: agent,
        },
      };
    if (name.endsWith("_document"))
      return {
        data: {
          cpf: "52998224725",
          name: "Synthetic Holder",
          email: "fixture@example.invalid",
          phone: "11999999999",
        },
      };
    if (name.endsWith("_claim")) {
      if (m.claimOutcome === "CLAIMED") m.status = "CLAIMED";
      return { data: { outcome: m.claimOutcome, onboardingId: onboarding, defaultAgentId: agent } };
    }
    if (name.endsWith("_complete")) {
      m.status = String(args.p_status);
      return { data: { onboardingId: onboarding, status: args.p_status, externalEffects: false } };
    }
    throw new Error("unexpected_rpc");
  });
  m.fetch.mockImplementation(async () => Response.json(found));
});
describe("native patient Edge execution", () => {
  it("denies unauthenticated requests before service/provider access", async () => {
    m.user.mockRejectedValue({ status: 401 });
    expect((await call()).status).toBe(401);
    expect(m.service).not.toHaveBeenCalled();
    expect(m.fetch).not.toHaveBeenCalled();
  });
  it("keeps new enrollment gate separate from existing clinical effects", async () => {
    m.env.delete("EVA_CLINIC_NATIVE_ENROLLMENT_ENABLED");
    expect((await call()).status).toBe(409);
    expect(m.rpc).not.toHaveBeenCalled();
    expect(m.fetch).not.toHaveBeenCalled();
  });
  it("requires explicit activation acknowledgement", async () => {
    expect((await call("provision", { acknowledge_provider_effect: false })).status).toBe(400);
    expect(m.rpc).not.toHaveBeenCalled();
    expect(m.fetch).not.toHaveBeenCalled();
  });
  it("does not claim or POST on a failed preflight GET", async () => {
    m.fetch.mockRejectedValue(new Error("network"));
    expect((await call()).status).toBe(500);
    expect(calls("_claim")).toHaveLength(0);
    expect(calls("_complete")).toHaveLength(0);
    expect(methods()).toEqual(["GET"]);
  });
  it("fails closed before any provider request when the shared token is absent", async () => {
    m.env.delete("MEDICAL_API_TOKEN");
    const response = await call();
    expect(response.status).toBe(409);
    expect(m.fetch).not.toHaveBeenCalled();
    expect(calls("_claim")).toHaveLength(0);
  });
  it("reuses an existing exact patient without creating or exposing credentials", async () => {
    const response = await call();
    const body = await response.json();
    expect(body.status).toBe("VERIFIED");
    expect(methods()).toEqual(["GET", "GET"]);
    expect(JSON.stringify(body)).not.toMatch(/52998224725|fixture-only|Synthetic Holder/);
    expect(calls("_complete")[0][1]).toMatchObject({
      p_status: "VERIFIED",
      p_provider_receipt_ref: "7",
    });
    expect(calls("_reconcile_context")[0][1].p_actor_user_id).toBe(actor);
  });
  it("performs one creation only after claim and a refreshed exact GET", async () => {
    m.fetch
      .mockResolvedValueOnce(Response.json(absent))
      .mockResolvedValueOnce(Response.json(absent))
      .mockResolvedValueOnce(Response.json({ ignored: true }))
      .mockResolvedValueOnce(Response.json(found));
    const response = await call();
    expect((await response.json()).status).toBe("VERIFIED");
    expect(methods()).toEqual(["GET", "GET", "POST", "GET"]);
    expect(calls("_claim")).toHaveLength(1);
    expect(JSON.parse(m.fetch.mock.calls[2][1].body)).toMatchObject({
      no_email: true,
      cpf: "52998224725",
    });
  });
  it("does not POST when another call owns the claim", async () => {
    m.claimOutcome = "IN_PROGRESS";
    m.fetch.mockResolvedValue(Response.json(absent));
    expect((await call()).status).toBe(200);
    expect(methods()).toEqual(["GET"]);
    expect(calls("_complete")).toHaveLength(0);
  });
  it("retains UNKNOWN after a possibly sent POST instead of replaying it", async () => {
    m.fetch
      .mockResolvedValueOnce(Response.json(absent))
      .mockResolvedValueOnce(Response.json(absent))
      .mockRejectedValueOnce(new Error("post_timeout"));
    const response = await call();
    expect(response.status).toBe(202);
    expect((await response.json()).status).toBe("UNKNOWN");
    expect(methods()).toEqual(["GET", "GET", "POST"]);
    expect(calls("_complete")[0][1].p_status).toBe("UNKNOWN");
  });
  it("UNKNOWN reconciliation performs GET only and no new claim", async () => {
    m.status = "UNKNOWN";
    const response = await call("reconcile");
    expect((await response.json()).status).toBe("VERIFIED");
    expect(methods()).toEqual(["GET"]);
    expect(calls("_claim")).toHaveLength(0);
  });
  it("a concurrent reconciliation miss cannot downgrade a live claim", async () => {
    m.status = "CLAIMED";
    m.fetch.mockResolvedValue(Response.json(absent));
    const response = await call("reconcile");
    expect(response.status).toBe(202);
    expect((await response.json()).status).toBe("IN_PROGRESS");
    expect(methods()).toEqual(["GET"]);
    expect(calls("_complete")).toHaveLength(0);
  });
  it("a lookup with two possible matches never claims or POSTs", async () => {
    m.fetch.mockResolvedValue(Response.json({ ...found, count: 2 }));
    expect((await call()).status).toBe(500);
    expect(calls("_claim")).toHaveLength(0);
    expect(methods()).toEqual(["GET"]);
  });
});
