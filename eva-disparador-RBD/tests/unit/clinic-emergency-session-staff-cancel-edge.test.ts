import { afterAll, beforeAll, beforeEach, describe, expect, it, vi } from "vitest";
import { z } from "zod";

// eva-clinic-emergency-session, actions "staff_cancel" and "staff_cancel_status"
// (20261031232910). Provider and database mocked; the global fetch throws, so nothing
// reaches the clinic.
type Handler = (request: Request) => Promise<Response>;
type Query = {
  select: () => Query;
  eq: (field: string, value: unknown) => Query;
  maybeSingle: () => Promise<{ data: Record<string, unknown> | null; error: unknown }>;
};

const m = vi.hoisted(() => ({
  handler: null as Handler | null,
  staffAuthorize: vi.fn(),
  patientAuthorize: vi.fn(),
  staffTarget: vi.fn(),
  staffClose: vi.fn(),
  patientTarget: vi.fn(),
  patientClose: vi.fn(),
  terminal: vi.fn(),
  claim: vi.fn(),
  cancel: vi.fn(),
  emergency: vi.fn(),
  user: vi.fn(),
  from: vi.fn(),
  eqs: [] as Array<[string, unknown]>,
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

const empresaId = "11111111-1111-4111-8111-111111111111";
const productId = "22222222-2222-4222-8222-222222222222";
const clientId = "33333333-3333-4333-8333-333333333333";
const reason = "Paciente avisou que não vai entrar";
const staffBody = {
  action: "staff_cancel",
  empresa_id: empresaId,
  beneficiary_client_id: clientId,
  reason,
};
const statusBody = {
  action: "staff_cancel_status",
  empresa_id: empresaId,
  beneficiary_client_id: clientId,
};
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
  consultationCode: "PA-STAFF-1",
  createdAt: new Date(Date.now() - 60_000).toISOString(),
  empresaId,
  productId,
  clientId,
  cpf: "52998224725",
  providerBaseUrl: base,
  accessKind: "PAID",
};

function userRpc(name: string, args?: Record<string, unknown>) {
  if (name === "eva_clinic_emergency_staff_cancel_authorize") return m.staffAuthorize(args);
  if (name === "eva_clinic_emergency_session_authorize") return m.patientAuthorize(args);
  throw new Error(`unexpected user RPC ${name}`);
}
function serviceRpc(name: string, args?: Record<string, unknown>) {
  if (name === "eva_clinic_emergency_session_staff_cancel_target") return m.staffTarget(args);
  if (name === "eva_clinic_emergency_session_staff_cancel_close") return m.staffClose(args);
  if (name === "eva_clinic_emergency_session_cancel_target") return m.patientTarget(args);
  if (name === "eva_clinic_emergency_session_cancel_close") return m.patientClose(args);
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
  m.eqs = [];
  vi.spyOn(console, "info").mockImplementation(() => undefined);
  vi.spyOn(console, "warn").mockImplementation(() => undefined);
  vi.spyOn(console, "error").mockImplementation(() => undefined);
  m.env = { MEDICAL_API_TOKEN: "provider-secret", EVA_CLINIC_REAL_EFFECTS: "1" };
  m.user.mockResolvedValue({ id: "staff-user-id" });
  m.staffAuthorize.mockResolvedValue({
    data: {
      scope: { empresaId, productId, beneficiaryClientId: clientId },
      provider,
      externalEffects: false,
    },
    error: null,
  });
  m.from.mockImplementation((table: string) => {
    const q: Query = {
      select: () => q,
      eq: (field, value) => {
        m.eqs.push([`${table}.${field}`, value]);
        return q;
      },
      maybeSingle: async () =>
        table === "agents"
          ? { data: { id: provider.defaultAgentId }, error: null }
          : { data: { base_url: base, default_agent_id: provider.defaultAgentId }, error: null },
    };
    return q;
  });
  m.staffTarget.mockResolvedValue({ data: { target, externalEffects: false }, error: null });
  m.staffClose.mockResolvedValue({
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
    consultation_code: "PA-STAFF-1",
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

function untouched() {
  expect(m.staffTarget).not.toHaveBeenCalled();
  expect(m.staffClose).not.toHaveBeenCalled();
  expect(m.cancel).not.toHaveBeenCalled();
}

describe("eva-clinic-emergency-session action staff_cancel", () => {
  it("authorizes the staff under its JWT, then ends the session's own code with the reason", async () => {
    const response = await call(staffBody);
    expect(response.status).toBe(200);
    expect(await response.json()).toEqual({
      ok: true,
      outcome: "CANCELED",
      newVisitAvailable: true,
      externalEffects: true,
    });
    expect(m.staffAuthorize).toHaveBeenCalledWith({
      p_empresa_id: empresaId,
      p_beneficiary_client_id: clientId,
    });
    expect(m.staffTarget).toHaveBeenCalledWith({
      p_actor_user_id: "staff-user-id",
      p_empresa_id: empresaId,
      p_product_id: productId,
      p_beneficiary_client_id: clientId,
    });
    expect(m.cancel).toHaveBeenCalledWith(
      { consultation_code: "PA-STAFF-1" },
      { base, token: "provider-secret" },
    );
    expect(m.staffClose).toHaveBeenCalledWith(
      expect.objectContaining({
        p_actor_user_id: "staff-user-id",
        p_attempt_id: attemptId,
        p_code: "PA-STAFF-1",
        p_provider_status: "ABANDONED",
        p_reason: reason,
      }),
    );
    // The provider config is the company's ACTIVE one, for the server-resolved product.
    expect(m.eqs).toContainEqual(["eva_clinic_product_config.product_id", productId]);
    expect(m.eqs).toContainEqual(["eva_clinic_product_config.empresa_id", empresaId]);
    // Never the patient path, never the start of a visit.
    expect(m.patientAuthorize).not.toHaveBeenCalled();
    expect(m.patientTarget).not.toHaveBeenCalled();
    expect(m.patientClose).not.toHaveBeenCalled();
    expect(m.claim).not.toHaveBeenCalled();
    expect(m.emergency).not.toHaveBeenCalled();
  });

  it("sends the reason trimmed and keeps it out of every log", async () => {
    await call({ ...staffBody, reason: `   ${reason}   ` });
    expect(m.staffClose).toHaveBeenCalledWith(expect.objectContaining({ p_reason: reason }));
    const text = logs();
    expect(text).toContain("clinic_emergency_session_staff_cancel");
    expect(text).not.toContain(reason);
    expect(text).not.toContain("52998224725");
    expect(text).not.toContain("PA-STAFF-1");
    expect(text).not.toContain("provider-secret");
  });

  it.each([
    ["no reason", { ...staffBody, reason: undefined }],
    ["a short reason", { ...staffBody, reason: "curto" }],
    ["a reason of spaces", { ...staffBody, reason: "              " }],
    ["a reason over 300 characters", { ...staffBody, reason: "x".repeat(301) }],
    ["a product id", { ...staffBody, product_id: productId }],
    ["a consultation code", { ...staffBody, consultation_code: "SOMEONE-ELSE" }],
    ["an attempt id", { ...staffBody, attempt_id: attemptId }],
    ["an actor id", { ...staffBody, actor_user_id: attemptId }],
    ["a non-uuid client", { ...staffBody, beneficiary_client_id: "lead-1" }],
    ["a reason on the status action", { ...statusBody, reason }],
  ])("rejects a body with %s before any call", async (_label, body) => {
    const response = await call(body as Record<string, unknown>);
    expect(response.status).not.toBe(200);
    expect(m.staffAuthorize).not.toHaveBeenCalled();
    untouched();
  });

  it("refuses staff without the capability (or another company, or a patient session)", async () => {
    m.staffAuthorize.mockResolvedValueOnce({
      data: null,
      error: { code: "42501", message: "Clinical access denied" },
    });
    const response = await call(staffBody);
    expect(response.status).toBe(403);
    expect(await response.json()).toEqual({ ok: false, error: "clinic_emergency_forbidden" });
    untouched();
  });

  it.each([
    ["another company", { empresaId: "99999999-9999-4999-8999-999999999999" }],
    ["another client", { beneficiaryClientId: "44444444-4444-4444-8444-444444444444" }],
    ["no product", { productId: "not-a-uuid" }],
  ])("refuses an authorization answer for %s", async (_label, change) => {
    m.staffAuthorize.mockResolvedValueOnce({
      data: {
        scope: { empresaId, productId, beneficiaryClientId: clientId, ...change },
        provider,
      },
      error: null,
    });
    expect((await call(staffBody)).status).toBe(403);
    untouched();
  });

  it("keeps the real-effects gate: off means no provider call", async () => {
    m.env.EVA_CLINIC_REAL_EFFECTS = "0";
    const response = await call(staffBody);
    expect(response.status).toBe(409);
    expect(await response.json()).toEqual({ ok: false, error: "clinic_real_effect_gate_off" });
    untouched();
  });

  it("refuses a provider that is not ACTIVE for the company", async () => {
    m.staffAuthorize.mockResolvedValueOnce({
      data: {
        scope: { empresaId, productId, beneficiaryClientId: clientId },
        provider: { ...provider, effectMode: "SHADOW" },
      },
      error: null,
    });
    expect((await call(staffBody)).status).toBe(409);
    untouched();
  });

  it("refuses a provider config whose agent belongs to another company", async () => {
    m.from.mockImplementation((table: string) => {
      const q: Query = {
        select: () => q,
        eq: () => q,
        maybeSingle: async () =>
          table === "agents"
            ? { data: null, error: null }
            : { data: { base_url: base, default_agent_id: provider.defaultAgentId }, error: null },
      };
      return q;
    });
    expect((await call(staffBody)).status).toBe(409);
    untouched();
  });

  it("flag off or the old free 207 visit: UNAVAILABLE without a provider call", async () => {
    for (const reasonCode of ["feature_disabled", "trial_not_cancelable"]) {
      m.staffTarget.mockResolvedValueOnce({
        data: { target: null, reason: reasonCode, externalEffects: false },
        error: null,
      });
      const response = await call(staffBody);
      expect(await response.json()).toEqual({
        ok: false,
        outcome: "UNAVAILABLE",
        externalEffects: false,
      });
    }
    // A TRIAL target that slipped through the SQL is refused in the shared module too.
    m.staffTarget.mockResolvedValueOnce({
      data: { target: { ...target, accessKind: "TRIAL" }, externalEffects: false },
      error: null,
    });
    expect(await (await call(staffBody)).json()).toMatchObject({ outcome: "UNAVAILABLE" });
    expect(m.cancel).not.toHaveBeenCalled();
    expect(m.staffClose).not.toHaveBeenCalled();
  });

  it("no open visit: NOT_OPEN without a provider call", async () => {
    m.staffTarget.mockResolvedValueOnce({
      data: { target: null, reason: "no_open_session", externalEffects: false },
      error: null,
    });
    expect(await (await call(staffBody)).json()).toEqual({
      ok: false,
      outcome: "NOT_OPEN",
      externalEffects: false,
    });
    expect(m.cancel).not.toHaveBeenCalled();
  });

  it("a doctor already attending (409): IN_CARE, nothing written", async () => {
    m.cancel.mockResolvedValueOnce({ outcome: "IN_CARE" });
    expect(await (await call(staffBody)).json()).toEqual({
      ok: false,
      outcome: "IN_CARE",
      externalEffects: true,
    });
    expect(m.staffClose).not.toHaveBeenCalled();
  });

  it("a second click finds the session closed: CANCELED without a new visit promise", async () => {
    m.cancel.mockResolvedValueOnce({
      outcome: "ENDED",
      consultation_code: "PA-STAFF-1",
      status: "ABANDONED",
      canceled: false,
    });
    m.staffClose.mockResolvedValueOnce({
      data: {
        attemptId,
        status: "CANCELED",
        alreadyClosed: true,
        usageRestored: false,
        newVisitAvailable: false,
      },
      error: null,
    });
    expect(await (await call(staffBody)).json()).toEqual({
      ok: true,
      outcome: "CANCELED",
      newVisitAvailable: false,
      externalEffects: true,
    });
  });

  it("closed meanwhile by another rule: ALREADY_ENDED", async () => {
    m.staffClose.mockResolvedValueOnce({
      data: { attemptId, status: "EXPIRED", alreadyClosed: true },
      error: null,
    });
    expect(await (await call(staffBody)).json()).toEqual({
      ok: true,
      outcome: "ALREADY_ENDED",
      externalEffects: true,
    });
  });

  it("provider timeout or 5xx: 503 retry-safe, nothing closed", async () => {
    m.cancel.mockRejectedValueOnce(Object.assign(new Error("timeout"), { status: 504 }));
    const response = await call(staffBody);
    expect(response.status).toBe(503);
    expect(await response.json()).toEqual({
      ok: false,
      error: "clinic_emergency_cancel_unavailable",
    });
    expect(m.staffClose).not.toHaveBeenCalled();
    expect(logs()).toContain("clinic_emergency_staff_cancel_failed");
  });

  it("the local close fails after the provider answered: 503, retry-safe", async () => {
    m.staffClose.mockResolvedValueOnce({ data: null, error: { code: "55000" } });
    expect((await call(staffBody)).status).toBe(503);
  });
});

describe("eva-clinic-emergency-session action staff_cancel_status", () => {
  it("answers available for staff with an open paid visit, never calling the provider", async () => {
    const response = await call(statusBody);
    expect(await response.json()).toEqual({ ok: true, available: true, externalEffects: false });
    expect(m.staffTarget).toHaveBeenCalledWith({
      p_actor_user_id: "staff-user-id",
      p_empresa_id: empresaId,
      p_product_id: productId,
      p_beneficiary_client_id: clientId,
    });
    expect(m.cancel).not.toHaveBeenCalled();
    expect(m.staffClose).not.toHaveBeenCalled();
    expect(m.patientTarget).not.toHaveBeenCalled();
  });

  it("answers not available when the flag is off", async () => {
    m.staffTarget.mockResolvedValueOnce({
      data: { target: null, reason: "feature_disabled", externalEffects: false },
      error: null,
    });
    expect(await (await call(statusBody)).json()).toEqual({
      ok: true,
      available: false,
      externalEffects: false,
    });
  });

  it("answers not available when the target read fails", async () => {
    m.staffTarget.mockResolvedValueOnce({ data: null, error: { code: "XX000" } });
    expect(await (await call(statusBody)).json()).toEqual({
      ok: true,
      available: false,
      externalEffects: false,
    });
  });

  it("refuses staff without the capability", async () => {
    m.staffAuthorize.mockResolvedValueOnce({ data: null, error: { code: "42501" } });
    expect((await call(statusBody)).status).toBe(403);
    expect(m.staffTarget).not.toHaveBeenCalled();
  });
});

describe("the patient action is not a staff path", () => {
  it("a patient cancel still goes only through the patient authorize and RPCs", async () => {
    m.patientAuthorize.mockResolvedValueOnce({
      data: { scope: { empresaId, productId, beneficiaryClientId: clientId }, provider },
      error: null,
    });
    m.patientTarget.mockResolvedValueOnce({
      data: { target: null, reason: "no_open_session", externalEffects: false },
      error: null,
    });
    await call({
      action: "cancel",
      empresa_id: empresaId,
      product_id: productId,
      beneficiary_client_id: clientId,
    });
    expect(m.patientAuthorize).toHaveBeenCalled();
    expect(m.patientTarget).toHaveBeenCalled();
    expect(m.staffAuthorize).not.toHaveBeenCalled();
    expect(m.staffTarget).not.toHaveBeenCalled();
  });

  it("a patient cancel body with a reason is rejected", async () => {
    const response = await call({
      action: "cancel",
      empresa_id: empresaId,
      product_id: productId,
      beneficiary_client_id: clientId,
      reason,
    });
    expect(response.status).not.toBe(200);
    expect(m.patientAuthorize).not.toHaveBeenCalled();
    expect(m.staffAuthorize).not.toHaveBeenCalled();
  });
});
