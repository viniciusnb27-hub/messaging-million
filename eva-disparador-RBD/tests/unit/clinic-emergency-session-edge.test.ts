import { afterAll, beforeAll, beforeEach, describe, expect, it, vi } from "vitest";
import { z } from "zod";

type Handler = (request: Request) => Promise<Response>;
type Query = {
  select: () => Query;
  eq: (field: string, value: unknown) => Query;
  maybeSingle: () => Promise<{ data: Record<string, unknown> | null; error: unknown }>;
};

const m = vi.hoisted(() => ({
  handler: null as Handler | null,
  authorize: vi.fn(),
  claim: vi.fn(),
  complete: vi.fn(),
  trialStatus: vi.fn(),
  trialClaim: vi.fn(),
  trialComplete: vi.fn(),
  provision: vi.fn(),
  from: vi.fn(),
  agentEq: vi.fn(),
  env: {} as Record<string, string>,
  user: vi.fn(),
  emergency: vi.fn(),
  approvedUrl: vi.fn((value: string) => value),
  recheck: vi.fn(),
}));

vi.mock("../../supabase/functions/_shared/clinic-emergency-session-recheck.ts", () => ({
  recheckEmergencySessionBeforeReuse: m.recheck,
}));

vi.mock("../../supabase/functions/_shared/clinic-trial-provisioning.ts", () => ({
  provisionClinicalTrial: m.provision,
}));

vi.mock("../../supabase/functions/_shared/mobmedical.ts", () => ({
  getMedicalConfigFromEnv: (base: string) => {
    const token = m.env.MEDICAL_API_TOKEN;
    if (!token)
      throw Object.assign(new Error("missing secret"), {
        status: 409,
        code: "missing_clinic_credentials",
      });
    return { base, token };
  },
  createEmergencyConsultation: m.emergency,
  assertApprovedProviderSessionUrl: m.approvedUrl,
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

const ids = {
  empresa_id: "11111111-1111-4111-8111-111111111111",
  product_id: "22222222-2222-4222-8222-222222222222",
  beneficiary_client_id: "33333333-3333-4333-8333-333333333333",
  idempotency_key: "44444444-4444-4444-8444-444444444444",
};
const provider = {
  enabled: true,
  configured: true,
  effectMode: "ACTIVE",
  defaultAgentId: "agent-id",
  baseUrl: "https://portal.mobimedical.com.br",
};
const attemptId = "55555555-5555-4555-8555-555555555555";

function userRpc(name: string, args?: Record<string, unknown>) {
  if (name === "eva_patient_clinic_trial_status") return m.trialStatus(args);
  if (name !== "eva_clinic_emergency_session_authorize")
    throw new Error(`unexpected user RPC ${name}`);
  return m.authorize(args);
}
function serviceRpc(name: string, args?: Record<string, unknown>) {
  if (name === "eva_clinic_trial_provisioning_claim") return m.trialClaim(args);
  if (name === "eva_clinic_trial_provisioning_complete") return m.trialComplete(args);
  if (name === "eva_clinic_emergency_session_claim") return m.claim(args);
  if (name === "eva_clinic_emergency_session_complete") return m.complete(args);
  throw new Error(`unexpected service RPC ${name}`);
}
const call = (body: Record<string, unknown> = ids) =>
  m.handler!(new Request("https://unit.invalid", { method: "POST", body: JSON.stringify(body) }));
const trialId = "66666666-6666-4666-8666-666666666666";
const trialContext = {
  trialId,
  empresaId: ids.empresa_id,
  productId: ids.product_id,
  clientId: ids.beneficiary_client_id,
  providerPlanId: 207,
  providerBaseUrl: provider.baseUrl,
  defaultAgentId: provider.defaultAgentId,
};
const trialRequest = { ...ids, trial_provisioning_id: trialId };

beforeAll(async () => {
  vi.stubGlobal("Deno", {
    env: {
      get: (key: string) => m.env[key],
    },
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
  m.env = {
    MEDICAL_API_TOKEN: "provider-secret",
    EVA_CLINIC_REAL_EFFECTS: "1",
    EVA_CLINIC_EMERGENCY_RETURN_URL: "https://app.yattatecnologia.com/clinic/return",
    EVA_CLINIC_PATIENT_ORIGIN: "https://app.yattatecnologia.com",
    EVA_PUBLIC_ORIGIN: "https://app.yattatecnologia.com",
  };
  m.user.mockResolvedValue({ id: "user-id" });
  m.recheck.mockResolvedValue({ outcome: "NONE", usageRestored: false });
  m.trialStatus.mockResolvedValue({ data: { ...trialContext, status: "READY" }, error: null });
  m.trialClaim.mockResolvedValue({
    data: {
      ...trialContext,
      status: "CLAIMED",
      cpf: "52998224725",
      name: "Paciente Teste",
    },
    error: null,
  });
  m.provision.mockResolvedValue({
    patientId: 123,
    degustacaoTagId: 45,
    receiptHash: "a".repeat(64),
  });
  m.trialComplete.mockResolvedValue({ data: { trialId, status: "VERIFIED" }, error: null });
  m.authorize.mockResolvedValue({
    data: {
      scope: {
        empresaId: ids.empresa_id,
        productId: ids.product_id,
        beneficiaryClientId: ids.beneficiary_client_id,
      },
      provider,
      externalEffects: false,
    },
    error: null,
  });
  m.from.mockImplementation((table: string) => {
    const q: Query = {
      select: () => q,
      eq: (field, value) => {
        m.agentEq(field, value);
        return q;
      },
      maybeSingle: async () =>
        table === "agents"
          ? { data: { id: provider.defaultAgentId }, error: null }
          : {
              data: {
                base_url: provider.baseUrl,
                default_agent_id: provider.defaultAgentId,
              },
              error: null,
            },
    };
    return q;
  });
  m.claim.mockResolvedValue({
    data: { outcome: "CLAIMED", attemptId, patientCpf: "12345678901" },
    error: null,
  });
  m.emergency.mockResolvedValue({
    consultation_code: "consultation-code",
    magic_link: "https://portal.mobimedical.com.br/session/opaque",
    created: true,
    expires_at: null,
  });
  m.complete.mockResolvedValue({
    data: {
      status: "ACTIVE",
      attemptId,
      consultationCode: "consultation-code",
      sessionUrl: "https://portal.mobimedical.com.br/session/opaque",
    },
    error: null,
  });
});

describe("eva-clinic-emergency-session HTTP edge", () => {
  it("verifies trial enrollment before reserving or opening the emergency", async () => {
    expect((await call(trialRequest)).status).toBe(200);
    expect(m.trialClaim).toHaveBeenCalledWith({
      p_trial_id: trialId,
      p_actor_user_id: "user-id",
      p_reconcile: false,
    });
    expect(m.provision).toHaveBeenCalledWith(
      expect.anything(),
      { base: provider.baseUrl, token: "provider-secret" },
      { trialId, cpf: "52998224725", name: "Paciente Teste", providerPlanId: 207 },
      "provision",
    );
    expect(m.trialComplete.mock.invocationCallOrder[0]).toBeLessThan(
      m.claim.mock.invocationCallOrder[0],
    );
    expect(m.claim.mock.invocationCallOrder[0]).toBeLessThan(
      m.emergency.mock.invocationCallOrder[0],
    );
  });
  it("rejects foreign trial scope before any provider or consumption", async () => {
    m.trialStatus.mockResolvedValueOnce({
      data: { ...trialContext, clientId: "foreign", status: "READY" },
      error: null,
    });
    expect((await call(trialRequest)).status).toBe(403);
    expect(m.provision).not.toHaveBeenCalled();
    expect(m.claim).not.toHaveBeenCalled();
  });
  it("does not provision when another worker owns the trial claim", async () => {
    m.trialClaim.mockResolvedValueOnce({ data: { status: "IN_PROGRESS" }, error: null });
    expect(await (await call(trialRequest)).json()).toMatchObject({ status: "IN_PROGRESS" });
    expect(m.provision).not.toHaveBeenCalled();
    expect(m.claim).not.toHaveBeenCalled();
  });
  it("records UNKNOWN but never consumes the trial after provider failure", async () => {
    m.provision.mockRejectedValueOnce(new Error("secret-provider-error"));
    const response = await call(trialRequest);
    expect(response.status).toBe(202);
    expect(JSON.stringify(await response.json())).not.toContain("secret-provider-error");
    expect(m.trialComplete).toHaveBeenCalledWith(expect.objectContaining({ p_status: "UNKNOWN" }));
    expect(m.claim).not.toHaveBeenCalled();
    expect(m.emergency).not.toHaveBeenCalled();
  });
  it("requires explicit reconciliation for UNKNOWN and uses GET-only mode", async () => {
    m.trialStatus.mockResolvedValue({ data: { ...trialContext, status: "UNKNOWN" }, error: null });
    expect((await call(trialRequest)).status).toBe(202);
    expect(m.trialClaim).not.toHaveBeenCalled();
    m.trialClaim.mockResolvedValueOnce({
      data: { ...trialContext, status: "UNKNOWN", cpf: "52998224725", name: "Paciente Teste" },
      error: null,
    });
    expect((await call({ ...trialRequest, reconcile_trial: true })).status).toBe(200);
    expect(m.trialClaim).toHaveBeenCalledWith(expect.objectContaining({ p_reconcile: true }));
    expect(m.provision.mock.calls[0][3]).toBe("reconcile");
  });
  it("does not reserve a consultation when the enrollment receipt is divergent", async () => {
    m.trialComplete.mockResolvedValueOnce({
      data: { trialId: "foreign", status: "VERIFIED" },
      error: null,
    });
    expect((await call(trialRequest)).status).toBe(202);
    expect(m.claim).not.toHaveBeenCalled();
  });
  it("keeps VERIFIED stable after a failed read-only recheck", async () => {
    m.trialStatus.mockResolvedValueOnce({
      data: { ...trialContext, status: "VERIFIED" },
      error: null,
    });
    m.trialClaim.mockResolvedValueOnce({
      data: { ...trialContext, status: "VERIFIED", cpf: "52998224725", name: "Paciente Teste" },
      error: null,
    });
    m.provision.mockRejectedValueOnce(new Error("provider-offline"));
    expect((await call(trialRequest)).status).toBe(202);
    expect(m.trialComplete).not.toHaveBeenCalled();
    expect(m.claim).not.toHaveBeenCalled();
  });
  it("leaves paid requests outside trial enrollment", async () => {
    expect((await call()).status).toBe(200);
    expect(m.trialStatus).not.toHaveBeenCalled();
    expect(m.provision).not.toHaveBeenCalled();
  });
  it("does not accept CPF, provider URLs, or entitlement evidence from the browser", async () => {
    const response = await call({ ...ids, cpf: "12345678901" });
    expect(response.status).toBe(500);
    expect(m.authorize).not.toHaveBeenCalled();
    expect(m.claim).not.toHaveBeenCalled();
    expect(m.emergency).not.toHaveBeenCalled();
  });

  it("denies a scope that does not exactly match the authenticated authorization", async () => {
    m.authorize.mockResolvedValueOnce({
      data: {
        scope: {
          empresaId: ids.empresa_id,
          productId: ids.product_id,
          beneficiaryClientId: "foreign",
        },
      },
      error: null,
    });
    expect((await call()).status).toBe(403);
    expect(m.from).not.toHaveBeenCalled();
    expect(m.claim).not.toHaveBeenCalled();
    expect(m.emergency).not.toHaveBeenCalled();
  });

  it("checks configured provider, agent company, and server-only return URL before claiming", async () => {
    const response = await call();
    expect(response.status).toBe(200);
    expect(m.agentEq).toHaveBeenCalledWith("id", provider.defaultAgentId);
    expect(m.agentEq).toHaveBeenCalledWith("empresa_id", ids.empresa_id);
    expect(m.claim).toHaveBeenCalledWith({
      p_actor_user_id: "user-id",
      p_empresa_id: ids.empresa_id,
      p_product_id: ids.product_id,
      p_beneficiary_client_id: ids.beneficiary_client_id,
      p_idempotency_key: ids.idempotency_key,
    });
    expect(m.emergency).toHaveBeenCalledWith(
      {
        cpf: "12345678901",
        external_url: "https://app.yattatecnologia.com/clinic/return",
      },
      { base: provider.baseUrl, token: "provider-secret" },
    );
    const body = await response.json();
    expect(JSON.stringify(body)).not.toContain("12345678901");
    expect(JSON.stringify(body)).not.toContain("provider-secret");
  });

  it("sends LSX back to the patient portal and rejects the staff CRM origin", async () => {
    m.env.EVA_CLINIC_PATIENT_ORIGIN = "https://app.mobimedical.com.br";
    m.env.EVA_CLINIC_EMERGENCY_RETURN_URL = "https://app.mobimedical.com.br/cliente/saude";
    expect((await call()).status).toBe(200);
    expect(m.emergency).toHaveBeenCalledWith(
      {
        cpf: "12345678901",
        external_url: "https://app.mobimedical.com.br/cliente/saude",
      },
      { base: provider.baseUrl, token: "provider-secret" },
    );

    m.env.EVA_CLINIC_EMERGENCY_RETURN_URL = "https://crm.yattatecnologia.com/cliente/saude";
    m.claim.mockClear();
    expect((await call()).status).toBe(409);
    expect(m.claim).not.toHaveBeenCalled();
  });

  it("fails closed without patient origin even when the staff CRM origin exists", async () => {
    delete m.env.EVA_CLINIC_PATIENT_ORIGIN;
    m.env.EVA_PUBLIC_ORIGIN = "https://crm.yattatecnologia.com";
    m.env.EVA_CLINIC_EMERGENCY_RETURN_URL = "https://crm.yattatecnologia.com/cliente/saude";

    expect((await call()).status).toBe(409);
    expect(m.claim).not.toHaveBeenCalled();
    expect(m.emergency).not.toHaveBeenCalled();
  });

  it("reuses only the durable active session and validates the provider URL", async () => {
    m.claim.mockResolvedValueOnce({
      data: {
        outcome: "ACTIVE",
        attemptId,
        consultationCode: "consultation-code",
        sessionUrl: "https://portal.mobimedical.com.br/session/opaque",
        reused: true,
      },
      error: null,
    });
    const response = await call();
    expect(response.status).toBe(200);
    expect(m.emergency).not.toHaveBeenCalled();
    expect(m.approvedUrl).toHaveBeenCalledWith("https://portal.mobimedical.com.br/session/opaque");
    expect(await response.json()).toMatchObject({
      status: "ACTIVE",
      reused: true,
      externalEffects: false,
    });
  });

  it("returns UNKNOWN without a repeat after an invoked provider errors", async () => {
    m.emergency.mockRejectedValueOnce(new Error("token=provider-secret"));
    const response = await call();
    expect(response.status).toBe(202);
    expect(await response.json()).toEqual({
      ok: false,
      status: "UNKNOWN",
      reason: "provider_outcome_unknown",
      blindRetryAllowed: false,
      externalEffects: true,
    });
    expect(m.complete).toHaveBeenCalledWith({
      p_attempt_id: attemptId,
      p_status: "UNKNOWN",
      p_consultation_code: null,
      p_magic_link: null,
      p_safe_error: "provider_outcome_unknown",
    });
    expect(JSON.stringify(m.complete.mock.calls)).not.toContain("provider-secret");
  });

  it("returns UNKNOWN when the ACTIVE receipt is missing or divergent", async () => {
    m.complete.mockResolvedValueOnce({
      data: { status: "ACTIVE", attemptId },
      error: null,
    });
    const response = await call();
    expect(response.status).toBe(202);
    expect(m.complete).toHaveBeenCalledTimes(2);
    expect(await response.json()).toMatchObject({ status: "UNKNOWN", blindRetryAllowed: false });
  });

  it("does not call the provider for IN_PROGRESS, UNKNOWN, or denied claims", async () => {
    for (const outcome of ["IN_PROGRESS", "UNKNOWN", "DENIED"]) {
      m.claim.mockResolvedValueOnce({ data: { outcome, reason: "not_ready" }, error: null });
      const response = await call();
      expect(response.status).toBe(outcome === "DENIED" ? 409 : 202);
      if (outcome !== "DENIED") {
        expect(await response.json()).toMatchObject({
          reason: "clinic_reconciliation_pending",
          externalEffects: false,
        });
      }
    }
    expect(m.emergency).not.toHaveBeenCalled();
  });

  it("rejects missing authentication before authorization or provider work", async () => {
    m.user.mockRejectedValueOnce(Object.assign(new Error(), { status: 401, code: "unauthorized" }));
    expect((await call()).status).toBe(401);
    expect(m.authorize).not.toHaveBeenCalled();
    expect(m.emergency).not.toHaveBeenCalled();
  });

  it("does not claim when the real-effects gate or return host is invalid", async () => {
    m.env.EVA_CLINIC_REAL_EFFECTS = "0";
    expect((await call()).status).toBe(409);
    expect(m.claim).not.toHaveBeenCalled();

    m.env.EVA_CLINIC_REAL_EFFECTS = "1";
    m.env.EVA_CLINIC_EMERGENCY_RETURN_URL = "https://localhost/clinic/return";
    expect((await call()).status).toBe(409);
    expect(m.claim).not.toHaveBeenCalled();
    expect(m.emergency).not.toHaveBeenCalled();
  });

  it("rejects malformed CLAIMED and reused ACTIVE records before a provider call", async () => {
    m.claim.mockResolvedValueOnce({
      data: { outcome: "CLAIMED", attemptId: "not-a-uuid", patientCpf: "12345678901" },
      error: null,
    });
    expect((await call()).status).toBe(409);

    m.claim.mockResolvedValueOnce({
      data: {
        outcome: "ACTIVE",
        attemptId,
        consultationCode: { unsafe: true },
        sessionUrl: "https://portal.mobimedical.com.br/session/opaque",
        reused: true,
      },
      error: null,
    });
    expect((await call()).status).toBe(503);
    expect(m.emergency).not.toHaveBeenCalled();
  });

  it("fails closed before claim or provider call when the shared API token is absent", async () => {
    delete m.env.MEDICAL_API_TOKEN;
    const response = await call();
    expect(response.status).toBe(409);
    expect(m.claim).not.toHaveBeenCalled();
    expect(m.emergency).not.toHaveBeenCalled();
    expect(JSON.stringify(await response.json())).not.toContain("provider-secret");
  });
  it("asks LSX history about an old link before the claim may reuse it", async () => {
    expect((await call()).status).toBe(200);
    expect(m.recheck).toHaveBeenCalledWith(
      {
        service: expect.objectContaining({ rpc: expect.any(Function) }),
        config: { base: provider.baseUrl, token: "provider-secret" },
      },
      {
        actorUserId: "user-id",
        empresaId: ids.empresa_id,
        productId: ids.product_id,
        beneficiaryClientId: ids.beneficiary_client_id,
      },
    );
    expect(m.recheck.mock.invocationCallOrder[0]).toBeLessThan(m.claim.mock.invocationCallOrder[0]);
  });
  it("opens a new visit after LSX proved the old one canceled", async () => {
    m.recheck.mockResolvedValueOnce({ outcome: "CANCELED", usageRestored: true });
    const response = await call();
    expect(response.status).toBe(200);
    expect(await response.json()).toMatchObject({
      status: "ACTIVE",
      reused: false,
      previousSessionClosed: true,
    });
    expect(m.emergency).toHaveBeenCalledTimes(1);
  });
  it("still reuses a link whose visit LSX reports open", async () => {
    m.recheck.mockResolvedValueOnce({ outcome: "OPEN", usageRestored: false });
    m.claim.mockResolvedValueOnce({
      data: {
        outcome: "ACTIVE",
        reused: true,
        attemptId,
        consultationCode: "consultation-code",
        sessionUrl: "https://portal.mobimedical.com.br/session/opaque",
      },
      error: null,
    });
    const body = await (await call()).json();
    expect(body).toMatchObject({ status: "ACTIVE", reused: true });
    expect(body).not.toHaveProperty("previousSessionClosed");
    expect(m.emergency).not.toHaveBeenCalled();
  });
  it("records the LSX OPEN proof and logs the reuse outcome in Portuguese", async () => {
    const info = vi.spyOn(console, "info").mockImplementation(() => undefined);
    m.recheck.mockResolvedValueOnce({ outcome: "OPEN", usageRestored: false, attemptId });
    m.claim.mockResolvedValueOnce({
      data: {
        outcome: "ACTIVE",
        reused: true,
        attemptId,
        consultationCode: "consultation-code",
        sessionUrl: "https://portal.mobimedical.com.br/session/opaque",
      },
      error: null,
    });
    await call();
    const line = JSON.parse(String(info.mock.calls.at(-1)?.[0]));
    expect(line).toMatchObject({
      event: "clinic_emergency_session_reused",
      reason_code: "reused_open_confirmed",
      recheck_outcome: "OPEN",
    });
    expect(line.message).toMatch(/LSX confirmou/);
    expect(JSON.stringify(line)).not.toContain("consultation-code");
    expect(JSON.stringify(line)).not.toContain("opaque");
    info.mockRestore();
  });
  it("logs that an unproven old session was expired and a new link was created", async () => {
    const info = vi.spyOn(console, "info").mockImplementation(() => undefined);
    m.recheck.mockResolvedValueOnce({
      outcome: "NONE",
      usageRestored: false,
      reason: "terminal_scope_not_ok",
    });
    const body = await (await call()).json();
    expect(body).toMatchObject({ status: "ACTIVE", reused: false });
    const line = JSON.parse(String(info.mock.calls.at(-1)?.[0]));
    expect(line).toMatchObject({
      event: "clinic_emergency_session_created",
      reason_code: "new_session_previous_expired",
      recheck_reason: "terminal_scope_not_ok",
    });
    expect(line.message).toMatch(/expirada/);
    info.mockRestore();
  });
  it.each(["clinic_payment_received_required", "clinic_trial_provider_verification_required"])(
    "answers %s with a clear no-benefit code and no provider call",
    async (reason) => {
      m.claim.mockResolvedValueOnce({ data: { outcome: "DENIED", reason }, error: null });
      const response = await call();
      expect(response.status).toBe(409);
      expect(await response.json()).toMatchObject({ error: "clinic_benefit_unavailable" });
      expect(m.emergency).not.toHaveBeenCalled();
    },
  );
});
