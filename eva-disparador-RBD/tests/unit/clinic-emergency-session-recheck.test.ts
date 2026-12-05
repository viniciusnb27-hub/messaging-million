import { beforeEach, describe, expect, it, vi } from "vitest";
const history = vi.hoisted(() => vi.fn());
vi.mock("../../supabase/functions/_shared/clinic-consultation-history.ts", () => ({
  lookupConsultationHistory: history,
}));
import { recheckEmergencySessionBeforeReuse } from "../../supabase/functions/_shared/clinic-emergency-session-recheck.ts";

const scope = {
  actorUserId: "99999999-9999-4999-8999-999999999999",
  empresaId: "11111111-1111-4111-8111-111111111111",
  productId: "22222222-2222-4222-8222-222222222222",
  beneficiaryClientId: "44444444-4444-4444-8444-444444444444",
};
const target = {
  attemptId: "33333333-3333-4333-8333-333333333333",
  consultationCode: "GAXIXBXPH4",
  createdAt: "2026-09-26T12:45:02.331352+00:00",
  empresaId: scope.empresaId,
  productId: scope.productId,
  clientId: scope.beneficiaryClientId,
  cpf: "52998224725",
  providerBaseUrl: "https://portal.mobimedical.com.br",
};
const config = { base: "https://portal.mobimedical.com.br", token: "unit_private_token" };
const canceled = {
  status: "CANCELED",
  clinicalCompleted: false,
  endedAt: null,
  receiptHash: "a".repeat(64),
};

function service(targetValue: unknown = target, record?: Record<string, unknown>) {
  const rpc = vi.fn(async (name: string) => {
    if (name === "eva_clinic_emergency_session_recheck_target")
      return { data: { target: targetValue, externalEffects: false }, error: null };
    if (name === "eva_clinic_consultation_terminal_record")
      return {
        data: record ?? {
          attemptId: target.attemptId,
          status: "CANCELED",
          clinicalCompleted: false,
          usageRestored: true,
          externalEffects: false,
        },
        error: null,
      };
    throw new Error(`unexpected ${name}`);
  });
  return { rpc };
}

describe("recheckEmergencySessionBeforeReuse", () => {
  beforeEach(() => {
    history.mockReset();
    history.mockResolvedValue({ status: "OPEN" });
  });

  it("passes on the reason when the database has no target", async () => {
    const s = {
      rpc: vi.fn(async () => ({
        data: { target: null, reason: "terminal_scope_not_ok", externalEffects: false },
        error: null,
      })),
    };
    await expect(
      recheckEmergencySessionBeforeReuse({ service: s, config }, scope),
    ).resolves.toEqual({
      outcome: "NONE",
      usageRestored: false,
      reason: "terminal_scope_not_ok",
    });
  });

  it("returns the attempt id with an OPEN proof", async () => {
    await expect(
      recheckEmergencySessionBeforeReuse({ service: service(), config }, scope),
    ).resolves.toEqual({ outcome: "OPEN", usageRestored: false, attemptId: target.attemptId });
  });

  it("does nothing when there is no active session to reuse", async () => {
    const s = service(null);
    await expect(
      recheckEmergencySessionBeforeReuse({ service: s, config }, scope),
    ).resolves.toMatchObject({ outcome: "NONE", usageRestored: false });
    expect(history).not.toHaveBeenCalled();
    expect(s.rpc).toHaveBeenCalledWith("eva_clinic_emergency_session_recheck_target", {
      p_actor_user_id: scope.actorUserId,
      p_empresa_id: scope.empresaId,
      p_product_id: scope.productId,
      p_beneficiary_client_id: scope.beneficiaryClientId,
    });
  });

  it("closes a session LSX history proves canceled and reports the restored use", async () => {
    history.mockResolvedValue(canceled);
    const s = service();
    await expect(
      recheckEmergencySessionBeforeReuse({ service: s, config }, scope),
    ).resolves.toEqual({ outcome: "CANCELED", usageRestored: true });
    expect(history).toHaveBeenCalledWith(expect.any(Function), config, {
      cpf: target.cpf,
      consultationCode: target.consultationCode,
      attemptCreatedAt: target.createdAt,
    });
    expect(s.rpc).toHaveBeenLastCalledWith("eva_clinic_consultation_terminal_record", {
      p_attempt_id: target.attemptId,
      p_code: target.consultationCode,
      p_status: "CANCELED",
      p_ended_at: null,
      p_receipt_hash: canceled.receiptHash,
      p_doctor_cpf_hash: null,
      p_doctor_crm_hash: null,
    });
  });

  it("keeps an open visit reusable", async () => {
    history.mockResolvedValue({ status: "OPEN" });
    const s = service();
    await expect(
      recheckEmergencySessionBeforeReuse({ service: s, config }, scope),
    ).resolves.toMatchObject({ outcome: "OPEN", usageRestored: false });
    expect(s.rpc).toHaveBeenCalledTimes(1);
  });

  it("never closes a session LSX history does not list", async () => {
    history.mockResolvedValue({ status: "NOT_FOUND" });
    const s = service();
    const result = await recheckEmergencySessionBeforeReuse({ service: s, config }, scope);
    expect(result).toMatchObject({ outcome: "UNVERIFIED", usageRestored: false });
    expect(s.rpc).toHaveBeenCalledTimes(1);
  });

  it("never closes a session when LSX history is unavailable", async () => {
    history.mockImplementation(async () => {
      throw new Error("clinic_history_unavailable");
    });
    const s = service();
    const result = await recheckEmergencySessionBeforeReuse({ service: s, config }, scope);
    expect(result).toMatchObject({ outcome: "UNVERIFIED", usageRestored: false });
    expect(s.rpc).toHaveBeenCalledTimes(1);
  });

  it.each([
    ["another beneficiary", { ...target, clientId: "55555555-5555-4555-8555-555555555555" }],
    ["another provider origin", { ...target, providerBaseUrl: "https://evil.invalid" }],
    ["a malformed CPF", { ...target, cpf: "123" }],
  ])("refuses a target for %s without calling LSX", async (_label, bad) => {
    const s = service(bad);
    await expect(
      recheckEmergencySessionBeforeReuse({ service: s, config }, scope),
    ).resolves.toMatchObject({ outcome: "UNVERIFIED", usageRestored: false });
    expect(history).not.toHaveBeenCalled();
  });

  it("does not trust a receipt the database did not confirm", async () => {
    history.mockResolvedValue(canceled);
    const s = service(target, { attemptId: target.attemptId, status: "FINISHED" });
    await expect(
      recheckEmergencySessionBeforeReuse({ service: s, config }, scope),
    ).resolves.toMatchObject({ outcome: "UNVERIFIED", usageRestored: false });
  });

  it("swallows an RPC failure so the claim keeps its own rules", async () => {
    const s = { rpc: vi.fn().mockRejectedValue(new Error("db down")) };
    await expect(
      recheckEmergencySessionBeforeReuse({ service: s, config }, scope),
    ).resolves.toMatchObject({ outcome: "UNVERIFIED", usageRestored: false });
  });
});
