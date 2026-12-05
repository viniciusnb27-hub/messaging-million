import { afterAll, beforeAll, beforeEach, describe, expect, it, vi } from "vitest";
import { z } from "zod";

// eva-clinic-emergency-session, action "cancel". Provider and database mocked;
// the global fetch throws, so nothing reaches the clinic.
type Handler = (request: Request) => Promise<Response>;
type Query = {
  select: () => Query;
  eq: (field: string, value: unknown) => Query;
  maybeSingle: () => Promise<{ data: Record<string, unknown> | null; error: unknown }>;
};

const m = vi.hoisted(() => ({
  handler: null as Handler | null,
  authorize: vi.fn(),
  target: vi.fn(),
  close: vi.fn(),
  terminal: vi.fn(),
  claim: vi.fn(),
  cancel: vi.fn(),
  emergency: vi.fn(),
  user: vi.fn(),
  from: vi.fn(),
  env: {} as Record<string, string>,
}));

vi.mock("../../supabase/functions/_shared/mobmedical.ts", () => ({
  getMedicalConfigFromEnv: (base: string) => {
    const token = m.env.MEDICAL_API_TOKEN;
    if (!token) throw Object.assign(new Error("missing secret"), { status: 409 });
    return { base, token };
  },
  createEmergencyConsultation: m.emergency,
  cancelEmergencyConsultation: m.cancel,
  assertApprovedProviderSessionUrl: (value: string) => value,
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
  createServiceClient: () => ({ from: m.from, rpc: serviceRpc }),
  createUserClient: () => ({ rpc: userRpc }),
  handlePreflight: () => null,
  requirePost: () => undefined,
  requireUser: m.user,
  readValidatedJson: async (r: Request, s: { parse: (value: unknown) => unknown }) =>
    s.parse(await r.json()),
  jsonResponse: (_: Request, status: number, body: unknown) => Response.json(body, { status }),
  errorResponse: (_: Request, error: { status?: number; code?: string }) =>
    Response.json(
      { ok: false, error: error.code ?? "internal_error" },
      { status: error.status ?? 500 },
    ),
  z,
}));

const scope = {
  empresa_id: "11111111-1111-4111-8111-111111111111",
  product_id: "22222222-2222-4222-8222-222222222222",
  beneficiary_client_id: "33333333-3333-4333-8333-333333333333",
};
const cancelBody = { action: "cancel", ...scope };
const provider = {
  enabled: true,
  configured: true,
  effectMode: "ACTIVE",
  defaultAgentId: "agent-id",
};
const base = "https://portal.mobimedical.com.br";
const attemptId = "55555555-5555-4555-8555-555555555555";
const target = {
  attemptId,
  consultationCode: "PA-OWN-1",
  createdAt: new Date(Date.now() - 60_000).toISOString(),
  empresaId: scope.empresa_id,
  productId: scope.product_id,
  clientId: scope.beneficiary_client_id,
  cpf: "52998224725",
  providerBaseUrl: base,
  accessKind: "PAID",
};

function userRpc(name: string, args?: Record<string, unknown>) {
  if (name !== "eva_clinic_emergency_session_authorize")
    throw new Error(`unexpected user RPC ${name}`);
  return m.authorize(args);
}
function serviceRpc(name: string, args?: Record<string, unknown>) {
  if (name === "eva_clinic_emergency_session_cancel_target") return m.target(args);
  if (name === "eva_clinic_emergency_session_cancel_close") return m.close(args);
  if (name === "eva_clinic_consultation_terminal_record") return m.terminal(args);
  if (name === "eva_clinic_emergency_session_claim") return m.claim(args);
  throw new Error(`unexpected service RPC ${name}`);
}
const call = (body: Record<string, unknown>) =>
  m.handler!(new Request("https://unit.invalid", { method: "POST", body: JSON.stringify(body) }));

beforeAll(async () => {
  vi.stubGlobal("Deno", {
    env: { get: (key: string) => m.env[key] },
    serve: (handler: Handler) => {
      m.handler = handler;
    },
  });
  vi.stubGlobal(
    "fetch",
    vi.fn(() => {
      throw new Error("NETWORK_FORBIDDEN");
    }),
  );
  await import("../../supabase/functions/eva-clinic-emergency-session/index.ts");
});
afterAll(() => vi.unstubAllGlobals());
beforeEach(() => {
  vi.clearAllMocks();
  vi.spyOn(console, "info").mockImplementation(() => undefined);
  vi.spyOn(console, "warn").mockImplementation(() => undefined);
  vi.spyOn(console, "error").mockImplementation(() => undefined);
  m.env = { MEDICAL_API_TOKEN: "provider-secret", EVA_CLINIC_REAL_EFFECTS: "1" };
  m.user.mockResolvedValue({ id: "user-id" });
  m.authorize.mockResolvedValue({
    data: {
      scope: {
        empresaId: scope.empresa_id,
        productId: scope.product_id,
        beneficiaryClientId: scope.beneficiary_client_id,
      },
      provider,
      externalEffects: false,
    },
    error: null,
  });
  m.from.mockImplementation((table: string) => {
    const q: Query = {
      select: () => q,
      eq: () => q,
      maybeSingle: async () =>
        table === "agents"
          ? { data: { id: provider.defaultAgentId }, error: null }
          : { data: { base_url: base, default_agent_id: provider.defaultAgentId }, error: null },
    };
    return q;
  });
  m.target.mockResolvedValue({ data: { target, externalEffects: false }, error: null });
  m.close.mockResolvedValue({
    data: {
      attemptId,
      status: "CANCELED",
      alreadyClosed: false,
      usageRestored: true,
      newVisitAvailable: true,
    },
    error: null,
  });
  m.cancel.mockResolvedValue({
    outcome: "ENDED",
    consultation_code: "PA-OWN-1",
    status: "ABANDONED",
    canceled: true,
  });
});

function logs() {
  return [console.info, console.warn, console.error]
    .flatMap((fn) => (fn as unknown as { mock: { calls: unknown[][] } }).mock.calls)
    .map((args) => args.join(" "))
    .join("\n");
}

describe("eva-clinic-emergency-session action cancel", () => {
  it("authorizes the caller for the scope, then cancels the session's own code", async () => {
    const response = await call(cancelBody);
    expect(response.status).toBe(200);
    expect(await response.json()).toEqual({
      ok: true,
      outcome: "CANCELED",
      newVisitAvailable: true,
      externalEffects: true,
    });
    expect(m.authorize).toHaveBeenCalledWith({
      p_empresa_id: scope.empresa_id,
      p_product_id: scope.product_id,
      p_beneficiary_client_id: scope.beneficiary_client_id,
    });
    expect(m.target).toHaveBeenCalledWith({
      p_actor_user_id: "user-id",
      p_empresa_id: scope.empresa_id,
      p_product_id: scope.product_id,
      p_beneficiary_client_id: scope.beneficiary_client_id,
    });
    expect(m.cancel).toHaveBeenCalledWith(
      { consultation_code: "PA-OWN-1" },
      { base, token: "provider-secret" },
    );
    expect(m.close).toHaveBeenCalledWith(
      expect.objectContaining({ p_actor_user_id: "user-id", p_attempt_id: attemptId }),
    );
    // The start path is never touched by a cancel.
    expect(m.claim).not.toHaveBeenCalled();
    expect(m.emergency).not.toHaveBeenCalled();
  });

  it.each([
    ["a consultation code", { ...cancelBody, consultation_code: "SOMEONE-ELSE" }],
    ["an attempt id", { ...cancelBody, attempt_id: attemptId }],
    ["an idempotency key", { ...cancelBody, idempotency_key: attemptId }],
    ["another action", { ...cancelBody, action: "delete" }],
  ])("rejects a body carrying %s before any call", async (_label, body) => {
    const response = await call(body);
    expect(response.status).not.toBe(200);
    expect(m.authorize).not.toHaveBeenCalled();
    expect(m.target).not.toHaveBeenCalled();
    expect(m.cancel).not.toHaveBeenCalled();
  });

  it("refuses a scope the caller cannot act on, without touching the provider", async () => {
    m.authorize.mockResolvedValueOnce({ data: null, error: { code: "42501" } });
    const response = await call(cancelBody);
    expect(response.status).toBe(403);
    expect(m.target).not.toHaveBeenCalled();
    expect(m.cancel).not.toHaveBeenCalled();
  });

  it("refuses an authorization answer for another beneficiary", async () => {
    m.authorize.mockResolvedValueOnce({
      data: {
        scope: {
          empresaId: scope.empresa_id,
          productId: scope.product_id,
          beneficiaryClientId: "44444444-4444-4444-8444-444444444444",
        },
        provider,
      },
      error: null,
    });
    expect((await call(cancelBody)).status).toBe(403);
    expect(m.cancel).not.toHaveBeenCalled();
  });

  it("keeps the real-effects gate: off means no provider call", async () => {
    m.env.EVA_CLINIC_REAL_EFFECTS = "0";
    const response = await call(cancelBody);
    expect(response.status).toBe(409);
    expect(m.cancel).not.toHaveBeenCalled();
  });

  it("does not need the patient return URL (start still does)", async () => {
    expect(m.env.EVA_CLINIC_EMERGENCY_RETURN_URL).toBeUndefined();
    expect((await call(cancelBody)).status).toBe(200);
  });

  it("409 in care: 200 ok=false IN_CARE, nothing written", async () => {
    m.cancel.mockResolvedValueOnce({ outcome: "IN_CARE" });
    const response = await call(cancelBody);
    expect(response.status).toBe(200);
    expect(await response.json()).toEqual({ ok: false, outcome: "IN_CARE", externalEffects: true });
    expect(m.close).not.toHaveBeenCalled();
    expect(m.terminal).not.toHaveBeenCalled();
  });

  it("no open session: 200 ok=false NOT_OPEN, provider untouched", async () => {
    m.target.mockResolvedValueOnce({
      data: { target: null, reason: "no_open_session" },
      error: null,
    });
    const response = await call(cancelBody);
    expect(await response.json()).toEqual({
      ok: false,
      outcome: "NOT_OPEN",
      externalEffects: false,
    });
    expect(m.cancel).not.toHaveBeenCalled();
  });

  it("404 without history proof: 200 ok=false NOT_CONFIRMED, nothing written", async () => {
    m.cancel.mockResolvedValueOnce({ outcome: "NOT_FOUND" });
    const response = await call(cancelBody);
    expect(await response.json()).toEqual({
      ok: false,
      outcome: "NOT_CONFIRMED",
      externalEffects: true,
    });
    expect(m.close).not.toHaveBeenCalled();
    expect(m.terminal).not.toHaveBeenCalled();
  });

  it("provider timeout: 503 retryable, nothing written", async () => {
    m.cancel.mockRejectedValueOnce(Object.assign(new Error("timeout"), { status: 503 }));
    const response = await call(cancelBody);
    expect(response.status).toBe(503);
    expect(await response.json()).toEqual({
      ok: false,
      error: "clinic_emergency_cancel_unavailable",
    });
    expect(m.close).not.toHaveBeenCalled();
  });

  it("logs codes only: no CPF, consultation code, token or link", async () => {
    await call(cancelBody);
    m.cancel.mockRejectedValueOnce(Object.assign(new Error("timeout"), { status: 503 }));
    await call(cancelBody);
    const text = logs();
    expect(text).toContain("clinic_emergency_session_cancel");
    for (const secret of ["52998224725", "PA-OWN-1", "provider-secret", "patient-login"])
      expect(text).not.toContain(secret);
  });

  it("flag off: 200 ok=false UNAVAILABLE and the provider is never called", async () => {
    m.target.mockResolvedValueOnce({
      data: { target: null, reason: "feature_disabled" },
      error: null,
    });
    const response = await call(cancelBody);
    expect(await response.json()).toEqual({
      ok: false,
      outcome: "UNAVAILABLE",
      externalEffects: false,
    });
    expect(m.cancel).not.toHaveBeenCalled();
    expect(m.close).not.toHaveBeenCalled();
  });

  it("old free 207 visit: UNAVAILABLE, never cancelled", async () => {
    m.target.mockResolvedValueOnce({
      data: { target: { ...target, accessKind: "TRIAL" } },
      error: null,
    });
    const response = await call(cancelBody);
    expect(await response.json()).toMatchObject({ ok: false, outcome: "UNAVAILABLE" });
    expect(m.cancel).not.toHaveBeenCalled();
  });

  it("a truthful success: newVisitAvailable false when the right has no use left", async () => {
    m.close.mockResolvedValueOnce({
      data: { attemptId, status: "CANCELED", alreadyClosed: false, newVisitAvailable: false },
      error: null,
    });
    expect(await (await call(cancelBody)).json()).toMatchObject({
      ok: true,
      outcome: "CANCELED",
      newVisitAvailable: false,
    });
  });
});

describe("eva-clinic-emergency-session action cancel_status", () => {
  const statusBody = { ...cancelBody, action: "cancel_status" };

  it("says the button may be offered for a PAID open visit, without calling the provider", async () => {
    const response = await call(statusBody);
    expect(response.status).toBe(200);
    expect(await response.json()).toEqual({ ok: true, available: true, externalEffects: false });
    expect(m.target).toHaveBeenCalledWith(expect.objectContaining({ p_actor_user_id: "user-id" }));
    expect(m.cancel).not.toHaveBeenCalled();
    expect(m.close).not.toHaveBeenCalled();
  });

  it.each([
    ["the flag is off", { data: { target: null, reason: "feature_disabled" }, error: null }],
    [
      "it is the old free 207 visit",
      { data: { target: null, reason: "trial_not_cancelable" }, error: null },
    ],
    [
      "a TRIAL target slipped through",
      { data: { target: { ...target, accessKind: "TRIAL" } }, error: null },
    ],
    ["there is no open visit", { data: { target: null, reason: "no_open_session" }, error: null }],
    ["the actor is refused (staff or stranger)", { data: null, error: { code: "42501" } }],
  ])("available=false when %s", async (_label, answer) => {
    m.target.mockResolvedValueOnce(answer);
    expect(await (await call(statusBody)).json()).toEqual({
      ok: true,
      available: false,
      externalEffects: false,
    });
    expect(m.cancel).not.toHaveBeenCalled();
  });

  it("rejects a status body carrying a consultation code", async () => {
    expect((await call({ ...statusBody, consultation_code: "X" })).status).not.toBe(200);
    expect(m.target).not.toHaveBeenCalled();
  });
});
