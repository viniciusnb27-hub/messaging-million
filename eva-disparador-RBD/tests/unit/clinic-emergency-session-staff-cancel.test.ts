import { describe, expect, it, vi } from "vitest";
import {
  cancelOpenEmergencySession,
  emergencyCancelAvailability,
} from "../../supabase/functions/_shared/clinic-emergency-session-cancel.ts";

// The shared cancel module with actor STAFF (20261031232910): the same outcome handling as
// the patient, through the staff RPCs only. Provider and database are mocked.
const config = { base: "https://portal.mobimedical.com.br", token: "unit-test-token" };
const scope = {
  actorUserId: "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa",
  empresaId: "11111111-1111-4111-8111-111111111111",
  productId: "22222222-2222-4222-8222-222222222222",
  beneficiaryClientId: "33333333-3333-4333-8333-333333333333",
};
const attemptId = "55555555-5555-4555-8555-555555555555";
const target = {
  attemptId,
  consultationCode: "PA-STAFF-1",
  createdAt: new Date(Date.now() - 60_000).toISOString(),
  empresaId: scope.empresaId,
  productId: scope.productId,
  clientId: scope.beneficiaryClientId,
  cpf: "52998224725",
  providerBaseUrl: config.base,
  accessKind: "PAID",
};

function service() {
  const calls: Array<{ name: string; input: Record<string, unknown> }> = [];
  return {
    calls,
    rpc: vi.fn(async (name: string, input: Record<string, unknown>) => {
      calls.push({ name, input });
      if (name.endsWith("_cancel_target")) return { data: { target }, error: null };
      if (name.endsWith("_cancel_close"))
        return {
          data: { attemptId, status: "CANCELED", alreadyClosed: false, newVisitAvailable: true },
          error: null,
        };
      throw new Error(`unexpected RPC ${name}`);
    }),
  };
}
const abandoned = vi.fn(async () => ({
  outcome: "ENDED" as const,
  consultation_code: "PA-STAFF-1",
  status: "ABANDONED",
  canceled: true,
}));

describe("cancelOpenEmergencySession actor STAFF", () => {
  it("uses only the staff RPCs and sends the reason to the close", async () => {
    const db = service();
    const result = await cancelOpenEmergencySession(
      { service: db, config, cancel: abandoned },
      { ...scope, actor: "STAFF", reason: "Paciente avisou que não vai entrar" },
    );
    expect(result.outcome).toBe("CANCELED");
    expect(db.calls.map((call) => call.name)).toEqual([
      "eva_clinic_emergency_session_staff_cancel_target",
      "eva_clinic_emergency_session_staff_cancel_close",
    ]);
    expect(db.calls[0].input).toEqual({
      p_actor_user_id: scope.actorUserId,
      p_empresa_id: scope.empresaId,
      p_product_id: scope.productId,
      p_beneficiary_client_id: scope.beneficiaryClientId,
    });
    expect(db.calls[1].input).toMatchObject({
      p_actor_user_id: scope.actorUserId,
      p_attempt_id: attemptId,
      p_code: "PA-STAFF-1",
      p_reason: "Paciente avisou que não vai entrar",
    });
  });

  it("the patient call is unchanged: patient RPCs and no reason", async () => {
    const db = service();
    await cancelOpenEmergencySession({ service: db, config, cancel: abandoned }, scope);
    expect(db.calls.map((call) => call.name)).toEqual([
      "eva_clinic_emergency_session_cancel_target",
      "eva_clinic_emergency_session_cancel_close",
    ]);
    expect(db.calls[1].input).not.toHaveProperty("p_reason");
  });

  it("availability for staff reads the staff target and never calls the provider", async () => {
    const db = service();
    expect(
      await emergencyCancelAvailability({ service: db, config }, { ...scope, actor: "STAFF" }),
    ).toEqual({ available: true, reason: "cancel_available" });
    expect(db.calls.map((call) => call.name)).toEqual([
      "eva_clinic_emergency_session_staff_cancel_target",
    ]);
  });
});
