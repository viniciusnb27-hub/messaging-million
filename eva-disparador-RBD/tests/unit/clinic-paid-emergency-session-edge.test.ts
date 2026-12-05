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
  paidStatus: vi.fn(),
  financialCommand: vi.fn(),
  sync: vi.fn(),
  from: vi.fn(),
  agentEq: vi.fn(),
  env: {} as Record<string, string>,
  user: vi.fn(),
  emergencyClaim: vi.fn(),
  emergencyComplete: vi.fn(),
  emergency: vi.fn(),
  approvedUrl: vi.fn((value: string) => value),
}));

vi.mock("../../supabase/functions/_shared/clinic-financial-plan-sync.ts", () => ({
  syncClinicFinancialPlan: m.sync,
  CLINIC_PROVIDER_REJECTED: "clinic_provider_rejected",
}));
vi.mock("../../supabase/functions/_shared/clinic-trial-provisioning.ts", () => ({
  provisionClinicalTrial: vi.fn(),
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
vi.mock("../../supabase/functions/_shared/clinic-readiness.ts", () => ({
  approvedClinicReturnUrl: (value: string) => value,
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
  readValidatedJson: async (request: Request, schema: { parse: (value: unknown) => unknown }) =>
    schema.parse(await request.json()),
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
  financial_provisioning_id: "55555555-5555-4555-8555-555555555555",
};
const provider = {
  enabled: true,
  configured: true,
  effectMode: "ACTIVE",
  defaultAgentId: "agent-id",
  baseUrl: "https://portal.mobimedical.com.br",
};
const syncId = ids.financial_provisioning_id;
const version = "a".repeat(64);
const scope = {
  empresaId: ids.empresa_id,
  productId: ids.product_id,
  beneficiaryClientId: ids.beneficiary_client_id,
};
const paid = {
  syncId,
  ...scope,
  clientId: ids.beneficiary_client_id,
  status: "READY",
  financialVersion: version,
  financialStatus: "PAGANTE",
  providerPlanId: 204,
  coverageUntil: "2026-11-07T00:00:00Z",
  cpf: "52998224725",
  name: "Paciente Teste",
  email: "patient@example.test",
  phone: "11999999999",
  providerBaseUrl: provider.baseUrl,
  defaultAgentId: provider.defaultAgentId,
  allowCreate: true,
  providerPatientId: null,
  holderCpf: null,
  trialId: null,
};
const requestBody = { ...ids };
const receipt = { patientId: 123, tagId: 45, receiptHash: "b".repeat(64) };

function userRpc(name: string, args?: Record<string, unknown>) {
  if (name === "eva_patient_clinic_paid_status") return m.paidStatus(args);
  if (name !== "eva_clinic_emergency_session_authorize")
    throw new Error(`unexpected user RPC ${name}`);
  return m.authorize(args);
}
function serviceRpc(name: string, args?: Record<string, unknown>) {
  if (name === "eva_clinic_financial_sync_command") return m.financialCommand(args);
  if (name === "eva_clinic_emergency_session_claim") return m.emergencyClaim(args);
  if (name === "eva_clinic_emergency_session_complete") return m.emergencyComplete(args);
  throw new Error(`unexpected service RPC ${name}`);
}
const call = (body: Record<string, unknown> = requestBody) =>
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
  m.env = {
    MEDICAL_API_TOKEN: "provider-secret",
    EVA_CLINIC_REAL_EFFECTS: "1",
    EVA_CLINIC_EMERGENCY_RETURN_URL: "https://app.yattatecnologia.com/clinic/return",
    EVA_CLINIC_PATIENT_ORIGIN: "https://app.yattatecnologia.com",
  };
  m.user.mockResolvedValue({ id: "user-id" });
  m.authorize.mockResolvedValue({ data: { scope, provider, externalEffects: false }, error: null });
  m.paidStatus.mockResolvedValue({ data: paid, error: null });
  m.financialCommand.mockImplementation(async ({ p_action }: Record<string, unknown>) => {
    if (p_action === "claim") return { data: { ...paid, status: "CLAIMED" }, error: null };
    if (p_action === "finish") return { data: { ...paid, status: "VERIFIED" }, error: null };
    if (p_action === "unknown") return { data: { ...paid, status: "UNKNOWN" }, error: null };
    throw new Error(`unexpected financial action ${String(p_action)}`);
  });
  m.sync.mockResolvedValue(receipt);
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
              data: { base_url: provider.baseUrl, default_agent_id: provider.defaultAgentId },
              error: null,
            },
    };
    return q;
  });
  m.emergencyClaim.mockResolvedValue({ data: { outcome: "IN_PROGRESS" }, error: null });
  m.emergencyComplete.mockResolvedValue({ data: { status: "UNKNOWN" }, error: null });
  m.emergency.mockResolvedValue({
    consultation_code: "consultation-code",
    magic_link: "https://portal.mobimedical.com.br/session/opaque",
    created: true,
    expires_at: null,
  });
});

describe("paid path of eva-clinic-emergency-session", () => {
  it("denies paid scope mismatch before helper, financial claim, or provider writes", async () => {
    m.paidStatus.mockResolvedValueOnce({ data: { ...paid, clientId: "foreign" }, error: null });
    const response = await call();
    expect(response.status).toBe(403);
    expect(m.sync).not.toHaveBeenCalled();
    expect(m.financialCommand).not.toHaveBeenCalled();
    expect(m.emergencyClaim).not.toHaveBeenCalled();
    expect(m.emergency).not.toHaveBeenCalled();
  });

  it("calls financial provisioning with the server-claimed version and creation permit before emergency claim", async () => {
    const response = await call();
    expect(response.status).toBe(202);
    expect(m.financialCommand).toHaveBeenNthCalledWith(
      1,
      expect.objectContaining({
        p_sync_id: syncId,
        p_actor_user_id: "user-id",
        p_action: "claim",
        p_input: { reconcile: false },
      }),
    );
    expect(m.sync).toHaveBeenCalledWith(
      expect.any(Function),
      { base: provider.baseUrl, token: "provider-secret" },
      expect.objectContaining({
        clientId: ids.beneficiary_client_id,
        cpf: paid.cpf,
        version,
        allowCreate: true,
      }),
      "provision",
    );
    expect(m.sync.mock.invocationCallOrder[0]).toBeLessThan(
      m.emergencyClaim.mock.invocationCallOrder[0],
    );
    expect(m.financialCommand).toHaveBeenNthCalledWith(
      2,
      expect.objectContaining({
        p_action: "finish",
        p_input: expect.objectContaining({
          financialVersion: version,
          providerPatientId: "123",
          tagId: "45",
          receiptHash: receipt.receiptHash,
        }),
      }),
    );
    expect(m.emergency).not.toHaveBeenCalled();
  });

  it("tells a Familiar extra person clearly when LSX refuses the enrollment", async () => {
    m.financialCommand.mockImplementation(async ({ p_action }: Record<string, unknown>) => {
      if (p_action === "claim")
        return {
          data: {
            ...paid,
            status: "CLAIMED",
            providerPlanId: 206,
            holderCpf: "11144477735",
            extraLife: true,
          },
          error: null,
        };
      if (p_action === "unknown") return { data: { ...paid, status: "UNKNOWN" }, error: null };
      throw new Error(`unexpected financial action ${String(p_action)}`);
    });
    m.sync.mockRejectedValueOnce(new Error("clinic_provider_rejected"));
    const response = await call();
    expect(response.status).toBe(409);
    expect(await response.json()).toMatchObject({ error: "clinic_extra_life_refused" });
    expect(m.financialCommand).toHaveBeenCalledWith(
      expect.objectContaining({ p_action: "unknown" }),
    );
    expect(m.emergency).not.toHaveBeenCalled();
  });

  it("keeps the generic UNKNOWN answer when a regular dependent hits a provider refusal", async () => {
    m.sync.mockRejectedValueOnce(new Error("clinic_provider_rejected"));
    const response = await call();
    expect(response.status).toBe(202);
    expect(m.emergency).not.toHaveBeenCalled();
  });

  it("requires explicit UNKNOWN reconciliation and routes it through read-only mode", async () => {
    m.paidStatus.mockResolvedValue({
      data: { ...paid, status: "UNKNOWN", allowCreate: false },
      error: null,
    });
    const pending = await call();
    expect(pending.status).toBe(202);
    expect(m.financialCommand).not.toHaveBeenCalled();
    expect(m.sync).not.toHaveBeenCalled();

    m.financialCommand.mockImplementation(
      async ({ p_action, p_input }: Record<string, unknown>) => {
        if (p_action === "claim")
          return { data: { ...paid, status: "UNKNOWN", allowCreate: false }, error: null };
        if (p_action === "finish") return { data: { ...paid, status: "VERIFIED" }, error: null };
        throw new Error(`unexpected action ${String(p_action)} ${JSON.stringify(p_input)}`);
      },
    );
    expect((await call({ ...requestBody, reconcile_financial: true })).status).toBe(202);
    expect(m.financialCommand).toHaveBeenCalledWith(
      expect.objectContaining({
        p_action: "claim",
        p_input: { reconcile: true },
      }),
    );
    expect(m.sync).toHaveBeenCalledWith(
      expect.any(Function),
      expect.any(Object),
      expect.any(Object),
      "reconcile",
    );
    expect(m.emergency).not.toHaveBeenCalled();
  });

  it("refuses to reserve emergency access when receipt storage is stale or mismatched", async () => {
    m.financialCommand.mockImplementation(async ({ p_action }: Record<string, unknown>) => {
      if (p_action === "claim") return { data: { ...paid, status: "CLAIMED" }, error: null };
      if (p_action === "finish") return { data: { ...paid, status: "UNKNOWN" }, error: null };
      if (p_action === "unknown") return { data: { ...paid, status: "UNKNOWN" }, error: null };
      throw new Error(`unexpected financial action ${String(p_action)}`);
    });
    const response = await call();
    expect(response.status).toBe(202);
    expect(await response.json()).toMatchObject({ status: "UNKNOWN", blindRetryAllowed: false });
    expect(m.financialCommand).toHaveBeenCalledWith(
      expect.objectContaining({ p_action: "unknown" }),
    );
    expect(m.emergencyClaim).not.toHaveBeenCalled();
    expect(m.emergency).not.toHaveBeenCalled();
  });

  it("rejects simultaneous trial and paid IDs before authorization or provider writes", async () => {
    const response = await call({
      ...requestBody,
      trial_provisioning_id: "66666666-6666-4666-8666-666666666666",
    });
    expect(response.status).toBe(500);
    expect(m.authorize).not.toHaveBeenCalled();
    expect(m.paidStatus).not.toHaveBeenCalled();
    expect(m.financialCommand).not.toHaveBeenCalled();
    expect(m.sync).not.toHaveBeenCalled();
    expect(m.emergencyClaim).not.toHaveBeenCalled();
    expect(m.emergency).not.toHaveBeenCalled();
  });

  it("rejects malformed paid claim context before calling either provider", async () => {
    m.financialCommand.mockResolvedValueOnce({
      data: { ...paid, status: "CLAIMED", financialVersion: "stale" },
      error: null,
    });
    const response = await call();
    expect(response.status).toBe(503);
    expect(await response.json()).toMatchObject({ error: "clinic_paid_claim_invalid" });
    expect(m.sync).not.toHaveBeenCalled();
    expect(m.emergencyClaim).not.toHaveBeenCalled();
    expect(m.emergency).not.toHaveBeenCalled();
  });

  it("reconciles VERIFIED paid provisioning read-only before the emergency claim", async () => {
    m.paidStatus.mockResolvedValueOnce({
      data: { ...paid, status: "VERIFIED", allowCreate: false },
      error: null,
    });
    m.financialCommand.mockImplementation(async ({ p_action }: Record<string, unknown>) => {
      if (p_action === "claim")
        return { data: { ...paid, status: "VERIFIED", allowCreate: false }, error: null };
      if (p_action === "finish")
        return { data: { ...paid, status: "VERIFIED", allowCreate: false }, error: null };
      throw new Error(`unexpected financial action ${String(p_action)}`);
    });
    expect((await call()).status).toBe(202);
    expect(m.financialCommand).toHaveBeenCalledWith(
      expect.objectContaining({
        p_action: "claim",
        p_input: { reconcile: true },
      }),
    );
    expect(m.sync).toHaveBeenCalledWith(
      expect.any(Function),
      expect.any(Object),
      expect.any(Object),
      "reconcile",
    );
    expect(m.emergency).not.toHaveBeenCalled();
  });

  it("abre a 2ª consulta de um plano já VERIFIED: claim completo, leitura na LSX, sem criar paciente", async () => {
    const verified = { ...paid, status: "VERIFIED", allowCreate: false };
    m.paidStatus.mockResolvedValue({ data: verified, error: null });
    m.financialCommand.mockImplementation(async ({ p_action }: Record<string, unknown>) => {
      if (p_action === "claim" || p_action === "finish") return { data: verified, error: null };
      throw new Error(`unexpected financial action ${String(p_action)}`);
    });
    m.emergencyClaim.mockResolvedValue({
      data: {
        outcome: "CLAIMED",
        attemptId: "55555555-5555-4555-8555-555555555555",
        patientCpf: paid.cpf,
      },
      error: null,
    });
    m.emergencyComplete.mockImplementation(async (args: Record<string, unknown>) => ({
      data: {
        status: "ACTIVE",
        attemptId: args.p_attempt_id,
        consultationCode: args.p_consultation_code,
        sessionUrl: args.p_magic_link,
      },
      error: null,
    }));
    const response = await call();
    expect(response.status).toBe(200);
    expect(await response.json()).toMatchObject({ status: "ACTIVE", reused: false });
    expect(m.sync).toHaveBeenCalledWith(
      expect.any(Function),
      expect.any(Object),
      expect.objectContaining({ allowCreate: false }),
      "reconcile",
    );
    expect(m.financialCommand).not.toHaveBeenCalledWith(
      expect.objectContaining({ p_action: "unknown" }),
    );
    expect(m.emergency).toHaveBeenCalledTimes(1);
  });
  it("plano VERIFIED com ficha diferente na LSX: reaplica o plano e abre a consulta", async () => {
    const verified = { ...paid, status: "VERIFIED", allowCreate: false, providerPatientId: "123" };
    m.paidStatus.mockResolvedValue({ data: verified, error: null });
    m.financialCommand.mockImplementation(async ({ p_action }: Record<string, unknown>) => {
      if (p_action === "claim" || p_action === "finish") return { data: verified, error: null };
      throw new Error(`unexpected financial action ${String(p_action)}`);
    });
    m.sync
      .mockRejectedValueOnce(new Error("clinic_financial_plan_reconciliation_required"))
      .mockResolvedValueOnce(receipt);
    m.emergencyClaim.mockResolvedValue({
      data: {
        outcome: "CLAIMED",
        attemptId: "55555555-5555-4555-8555-555555555555",
        patientCpf: paid.cpf,
      },
      error: null,
    });
    m.emergencyComplete.mockImplementation(async (args: Record<string, unknown>) => ({
      data: {
        status: "ACTIVE",
        attemptId: args.p_attempt_id,
        consultationCode: args.p_consultation_code,
        sessionUrl: args.p_magic_link,
      },
      error: null,
    }));
    const response = await call();
    expect(response.status).toBe(200);
    expect(m.sync).toHaveBeenNthCalledWith(
      1,
      expect.any(Function),
      expect.any(Object),
      expect.objectContaining({ allowCreate: false, providerPatientId: 123 }),
      "reconcile",
    );
    expect(m.sync).toHaveBeenNthCalledWith(
      2,
      expect.any(Function),
      expect.any(Object),
      expect.objectContaining({ allowCreate: false, providerPatientId: 123 }),
      "provision",
    );
    expect(m.emergency).toHaveBeenCalledTimes(1);
  });

  it("plano VERIFIED com a LSX fora do ar: erro claro, sem 'em verificação' e sem marcar UNKNOWN", async () => {
    const verified = { ...paid, status: "VERIFIED", allowCreate: false };
    m.paidStatus.mockResolvedValue({ data: verified, error: null });
    m.financialCommand.mockImplementation(async ({ p_action }: Record<string, unknown>) => {
      if (p_action === "claim") return { data: verified, error: null };
      throw new Error(`unexpected financial action ${String(p_action)}`);
    });
    m.sync.mockRejectedValueOnce(new Error("clinic_provider_unavailable"));
    const response = await call();
    expect(response.status).toBe(503);
    expect(await response.json()).toMatchObject({ error: "clinic_paid_check_failed" });
    expect(m.sync).toHaveBeenCalledTimes(1);
    expect(m.emergencyClaim).not.toHaveBeenCalled();
  });

  it("READY que falha na LSX continua UNKNOWN (escrita incerta) e não tenta reaplicar", async () => {
    m.sync.mockRejectedValueOnce(new Error("clinic_financial_plan_reconciliation_required"));
    const response = await call();
    expect(response.status).toBe(202);
    expect(await response.json()).toMatchObject({ status: "UNKNOWN" });
    expect(m.sync).toHaveBeenCalledTimes(1);
  });
});
