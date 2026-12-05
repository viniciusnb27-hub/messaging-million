import { beforeEach, describe, expect, it, vi } from "vitest";
import {
  abandonmentReceiptHash,
  cancelOpenEmergencySession,
  emergencyCancelAvailability,
  EmergencyCancelRetryableError,
} from "../../supabase/functions/_shared/clinic-emergency-session-cancel.ts";
import { lookupConsultationHistory } from "../../supabase/functions/_shared/clinic-consultation-history.ts";
import { MobMedicalError } from "../../supabase/functions/_shared/mobmedical.ts";

// Provider and database are mocked: nothing reaches the clinic or Supabase.
const config = { base: "https://portal.mobimedical.com.br", token: "unit-test-token" };
const scope = {
  actorUserId: "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa",
  empresaId: "11111111-1111-4111-8111-111111111111",
  productId: "22222222-2222-4222-8222-222222222222",
  beneficiaryClientId: "33333333-3333-4333-8333-333333333333",
};
const attemptId = "55555555-5555-4555-8555-555555555555";
const cpf = "52998224725";
const target = {
  attemptId,
  consultationCode: "PA-OWN-1",
  createdAt: new Date(Date.now() - 60_000).toISOString(),
  empresaId: scope.empresaId,
  productId: scope.productId,
  clientId: scope.beneficiaryClientId,
  cpf,
  providerBaseUrl: config.base,
  accessKind: "PAID",
};

type Rpc = (
  name: string,
  input: Record<string, unknown>,
) => Promise<{ data: unknown; error: unknown }>;

function harness(overrides: Partial<Record<string, Rpc>> = {}) {
  const calls: Array<{ name: string; input: Record<string, unknown> }> = [];
  const handlers: Record<string, Rpc> = {
    eva_clinic_emergency_session_cancel_target: async () => ({
      data: { target, externalEffects: false },
      error: null,
    }),
    eva_clinic_emergency_session_cancel_close: async () => ({
      data: {
        attemptId,
        status: "CANCELED",
        alreadyClosed: false,
        usageRestored: true,
        newVisitAvailable: true,
        externalEffects: false,
      },
      error: null,
    }),
    eva_clinic_consultation_terminal_record: async (_name, input) => ({
      data: {
        attemptId: input.p_attempt_id,
        status: input.p_status,
        usageRestored: false,
        externalEffects: false,
      },
      error: null,
    }),
    ...overrides,
  };
  const service = {
    rpc: vi.fn((name: string, input: Record<string, unknown>) => {
      calls.push({ name, input });
      const handler = handlers[name];
      if (!handler) throw new Error(`unexpected RPC ${name}`);
      return handler(name, input);
    }),
  };
  return { service, calls };
}

function historyFetcher(items: Array<Record<string, unknown>>) {
  return vi.fn(
    async () =>
      new Response(JSON.stringify({ count: items.length, next: null, results: items }), {
        status: 200,
      }),
  ) as unknown as typeof fetch;
}

function historyItem(status: string, extra: Record<string, unknown> = {}) {
  const now = Date.now();
  return {
    type: "POOL",
    code: target.consultationCode,
    meeting_status: status,
    patient: { cpf },
    start_at: new Date(now - 30_000).toISOString().replace(/\.\d+Z$/, "Z"),
    end_at: new Date(now - 30_000).toISOString().replace(/\.\d+Z$/, "Z"),
    ...extra,
  };
}

describe("cancelOpenEmergencySession", () => {
  const cancel = vi.fn();
  beforeEach(() => cancel.mockReset());

  it("reads the code from EVA's open session of the authorized scope, never from input", async () => {
    const { service, calls } = harness();
    cancel.mockResolvedValueOnce({
      outcome: "ENDED",
      consultation_code: target.consultationCode,
      status: "ABANDONED",
      canceled: true,
    });
    const result = await cancelOpenEmergencySession({ service, config, cancel }, scope);
    expect(calls[0]).toEqual({
      name: "eva_clinic_emergency_session_cancel_target",
      input: {
        p_actor_user_id: scope.actorUserId,
        p_empresa_id: scope.empresaId,
        p_product_id: scope.productId,
        p_beneficiary_client_id: scope.beneficiaryClientId,
      },
    });
    expect(cancel).toHaveBeenCalledWith({ consultation_code: "PA-OWN-1" }, config);
    expect(result).toEqual({
      outcome: "CANCELED",
      reason: "provider_canceled",
      providerInvoked: true,
      usageRestored: true,
      newVisitAvailable: true,
    });
  });

  it("closes through the canonical close RPC with a history-shaped abandonment receipt", async () => {
    const { service, calls } = harness();
    cancel.mockResolvedValueOnce({
      outcome: "ENDED",
      consultation_code: target.consultationCode,
      status: "ABANDONED",
      canceled: true,
    });
    await cancelOpenEmergencySession({ service, config, cancel }, scope);
    const close = calls.find((call) => call.name === "eva_clinic_emergency_session_cancel_close");
    expect(close?.input).toEqual({
      p_actor_user_id: scope.actorUserId,
      p_attempt_id: attemptId,
      p_code: "PA-OWN-1",
      p_provider_status: "ABANDONED",
      p_provider_canceled: true,
      p_receipt_hash: await abandonmentReceiptHash(cpf, "PA-OWN-1", "ABANDONED"),
    });
    expect(String(close?.input.p_receipt_hash)).toMatch(/^[0-9a-f]{64}$/);
  });

  it("writes the same receipt the history check writes for that abandonment (no conflict in a race)", async () => {
    const history = await lookupConsultationHistory(
      historyFetcher([historyItem("ABANDONED")]),
      config,
      {
        cpf,
        consultationCode: target.consultationCode,
        attemptCreatedAt: target.createdAt,
      },
    );
    expect(history.status).toBe("CANCELED");
    expect("receiptHash" in history && history.receiptHash).toBe(
      await abandonmentReceiptHash(cpf, target.consultationCode, "ABANDONED"),
    );
  });

  it("treats canceled=false with ABANDONED as the same close (idempotent retry)", async () => {
    const { service } = harness();
    cancel.mockResolvedValueOnce({
      outcome: "ENDED",
      consultation_code: target.consultationCode,
      status: "ABANDONED",
      canceled: false,
    });
    await expect(
      cancelOpenEmergencySession({ service, config, cancel }, scope),
    ).resolves.toMatchObject({
      outcome: "CANCELED",
      reason: "provider_already_abandoned",
    });
  });

  it("double click / two tabs: the second close finds the session closed and changes nothing", async () => {
    let closed = false;
    const { service } = harness({
      // The real RPC locks the session row: whoever comes second sees CANCELED.
      eva_clinic_emergency_session_cancel_close: async () => {
        const first = !closed;
        closed = true;
        return {
          data: {
            attemptId,
            status: "CANCELED",
            alreadyClosed: !first,
            usageRestored: first,
            externalEffects: false,
          },
          error: null,
        };
      },
    });
    cancel
      .mockResolvedValueOnce({
        outcome: "ENDED",
        consultation_code: "PA-OWN-1",
        status: "ABANDONED",
        canceled: true,
      })
      .mockResolvedValueOnce({
        outcome: "ENDED",
        consultation_code: "PA-OWN-1",
        status: "ABANDONED",
        canceled: false,
      });
    const [one, two] = await Promise.all([
      cancelOpenEmergencySession({ service, config, cancel }, scope),
      cancelOpenEmergencySession({ service, config, cancel }, scope),
    ]);
    expect([one.outcome, two.outcome]).toEqual(["CANCELED", "CANCELED"]);
    expect([one.usageRestored, two.usageRestored].filter(Boolean)).toHaveLength(1);
    // As duas chamadas correm juntas: qualquer uma pode chegar depois ao fechamento.
    expect([one.reason, two.reason]).toContain("session_already_canceled");
  });

  it("reports a session closed meanwhile by another rule as ALREADY_ENDED", async () => {
    const { service } = harness({
      eva_clinic_emergency_session_cancel_close: async () => ({
        data: { attemptId, status: "EXPIRED", alreadyClosed: true, usageRestored: false },
        error: null,
      }),
    });
    cancel.mockResolvedValueOnce({
      outcome: "ENDED",
      consultation_code: "PA-OWN-1",
      status: "CANCELED",
      canceled: false,
    });
    await expect(cancelOpenEmergencySession({ service, config, cancel }, scope)).resolves.toEqual({
      outcome: "ALREADY_ENDED",
      reason: "session_expired",
      providerInvoked: true,
      usageRestored: false,
      newVisitAvailable: false,
    });
  });

  it("409: a professional is attending, nothing is written", async () => {
    const { service, calls } = harness();
    cancel.mockResolvedValueOnce({ outcome: "IN_CARE" });
    await expect(cancelOpenEmergencySession({ service, config, cancel }, scope)).resolves.toEqual({
      outcome: "IN_CARE",
      reason: "provider_in_care",
      providerInvoked: true,
      usageRestored: false,
      newVisitAvailable: false,
    });
    expect(calls.map((call) => call.name)).toEqual(["eva_clinic_emergency_session_cancel_target"]);
  });

  it.each(["NOT_EMERGENCY", "NOT_FOUND"] as const)(
    "%s: only the existing history proof may close the session",
    async (outcome) => {
      const { service, calls } = harness();
      cancel.mockResolvedValueOnce({ outcome });
      const result = await cancelOpenEmergencySession(
        { service, config, cancel, fetcher: historyFetcher([historyItem("ABANDONED")]) },
        scope,
      );
      expect(result.outcome).toBe("ALREADY_ENDED");
      expect(calls.map((call) => call.name)).toEqual([
        "eva_clinic_emergency_session_cancel_target",
        "eva_clinic_consultation_terminal_record",
      ]);
      expect(calls[1].input).toMatchObject({ p_attempt_id: attemptId, p_status: "CANCELED" });
    },
  );

  it.each([
    ["history still OPEN", [historyItem("WAITING")]],
    ["history without the visit", []],
  ])("400/404 with %s: neutral NOT_CONFIRMED and no write", async (_label, items) => {
    const { service, calls } = harness();
    cancel.mockResolvedValueOnce({ outcome: "NOT_FOUND" });
    const result = await cancelOpenEmergencySession(
      { service, config, cancel, fetcher: historyFetcher(items) },
      scope,
    );
    expect(result.outcome).toBe("NOT_CONFIRMED");
    expect(calls.map((call) => call.name)).toEqual(["eva_clinic_emergency_session_cancel_target"]);
  });

  it("400/404 when the history lookup itself fails: NOT_CONFIRMED, no write", async () => {
    const { service, calls } = harness();
    cancel.mockResolvedValueOnce({ outcome: "NOT_EMERGENCY" });
    const fetcher = vi.fn(async () => new Response("", { status: 502 })) as unknown as typeof fetch;
    const result = await cancelOpenEmergencySession({ service, config, cancel, fetcher }, scope);
    expect(result.outcome).toBe("NOT_CONFIRMED");
    expect(calls).toHaveLength(1);
  });

  it("FINISHED (already attended) is recorded only from history proof with the doctor, never as a cancellation", async () => {
    const { service, calls } = harness();
    cancel.mockResolvedValueOnce({
      outcome: "ENDED",
      consultation_code: "PA-OWN-1",
      status: "FINISHED",
      canceled: false,
    });
    const now = Date.now();
    const finished = historyItem("FINISHED", {
      start_at: new Date(now - 20_000).toISOString(),
      end_at: new Date(now - 10_000).toISOString(),
      doctor: { cpf: "11144477735", name: "Dra. Sintética", crm: "CRM-PR 1" },
    });
    const result = await cancelOpenEmergencySession(
      { service, config, cancel, fetcher: historyFetcher([finished]) },
      scope,
    );
    expect(result.outcome).toBe("ALREADY_ENDED");
    expect(calls.some((call) => call.name === "eva_clinic_emergency_session_cancel_close")).toBe(
      false,
    );
    expect(calls[1].input).toMatchObject({ p_status: "FINISHED" });
  });

  it("FINISHED without history proof: NOT_CONFIRMED and no write", async () => {
    const { service, calls } = harness();
    cancel.mockResolvedValueOnce({
      outcome: "ENDED",
      consultation_code: "PA-OWN-1",
      status: "FINISHED",
      canceled: false,
    });
    const result = await cancelOpenEmergencySession(
      { service, config, cancel, fetcher: historyFetcher([]) },
      scope,
    );
    expect(result).toMatchObject({ outcome: "NOT_CONFIRMED", providerInvoked: true });
    expect(calls).toHaveLength(1);
  });

  it.each([
    [
      "timeout",
      new MobMedicalError(503, "", "cancelEmergencyConsultation unavailable"),
      "provider_http_503",
    ],
    ["provider 500", new MobMedicalError(500, "", "failed"), "provider_http_500"],
    ["unknown error", new Error("boom"), "provider_unavailable"],
  ])("%s: retryable, nothing changed locally", async (_label, failure, reason) => {
    const { service, calls } = harness();
    cancel.mockRejectedValueOnce(failure);
    const error = await cancelOpenEmergencySession({ service, config, cancel }, scope).catch(
      (caught: unknown) => caught,
    );
    expect(error).toBeInstanceOf(EmergencyCancelRetryableError);
    expect((error as EmergencyCancelRetryableError).reason).toBe(reason);
    expect(calls).toHaveLength(1);
  });

  it("provider canceled but the local receipt failed: retryable (the next try replays)", async () => {
    const { service } = harness({
      eva_clinic_emergency_session_cancel_close: async () => ({
        data: null,
        error: { code: "57014" },
      }),
    });
    cancel.mockResolvedValueOnce({
      outcome: "ENDED",
      consultation_code: "PA-OWN-1",
      status: "ABANDONED",
      canceled: true,
    });
    await expect(
      cancelOpenEmergencySession({ service, config, cancel }, scope),
    ).rejects.toMatchObject({
      reason: "cancel_close_failed",
      providerInvoked: true,
    });
  });

  it("refuses a close answer for another attempt", async () => {
    const { service } = harness({
      eva_clinic_emergency_session_cancel_close: async () => ({
        data: { attemptId: "66666666-6666-4666-8666-666666666666", status: "CANCELED" },
        error: null,
      }),
    });
    cancel.mockResolvedValueOnce({
      outcome: "ENDED",
      consultation_code: "PA-OWN-1",
      status: "ABANDONED",
      canceled: true,
    });
    await expect(
      cancelOpenEmergencySession({ service, config, cancel }, scope),
    ).rejects.toBeInstanceOf(EmergencyCancelRetryableError);
  });

  it("no open session: NOT_OPEN without calling the provider", async () => {
    const { service } = harness({
      eva_clinic_emergency_session_cancel_target: async () => ({
        data: { target: null, reason: "no_open_session" },
        error: null,
      }),
    });
    await expect(cancelOpenEmergencySession({ service, config, cancel }, scope)).resolves.toEqual({
      outcome: "NOT_OPEN",
      reason: "no_open_session",
      providerInvoked: false,
      usageRestored: false,
      newVisitAvailable: false,
    });
    expect(cancel).not.toHaveBeenCalled();
  });

  it.each(["session_not_active", "terminal_scope_not_ok", "identity_document_missing"])(
    "target refused (%s): NOT_CONFIRMED without calling the provider",
    async (reason) => {
      const { service } = harness({
        eva_clinic_emergency_session_cancel_target: async () => ({
          data: { target: null, reason },
          error: null,
        }),
      });
      await expect(
        cancelOpenEmergencySession({ service, config, cancel }, scope),
      ).resolves.toMatchObject({
        outcome: "NOT_CONFIRMED",
        reason,
      });
      expect(cancel).not.toHaveBeenCalled();
    },
  );

  it.each([
    ["another person's session", { ...target, clientId: "44444444-4444-4444-8444-444444444444" }],
    ["another company", { ...target, empresaId: "77777777-7777-4777-8777-777777777777" }],
    ["another clinic origin", { ...target, providerBaseUrl: "https://attacker.invalid" }],
    ["a code with spaces", { ...target, consultationCode: "PA 1" }],
  ])("never cancels %s", async (_label, foreign) => {
    const { service } = harness({
      eva_clinic_emergency_session_cancel_target: async () => ({
        data: { target: foreign },
        error: null,
      }),
    });
    await expect(
      cancelOpenEmergencySession({ service, config, cancel }, scope),
    ).resolves.toMatchObject({
      outcome: "NOT_CONFIRMED",
      reason: "cancel_target_invalid",
    });
    expect(cancel).not.toHaveBeenCalled();
  });

  it("target RPC failure (denied actor, database down): retryable, provider untouched", async () => {
    const { service } = harness({
      eva_clinic_emergency_session_cancel_target: async () => ({
        data: null,
        error: { code: "42501", message: "Clinical access denied" },
      }),
    });
    await expect(
      cancelOpenEmergencySession({ service, config, cancel }, scope),
    ).rejects.toMatchObject({
      reason: "cancel_target_rpc_failed",
      providerInvoked: false,
    });
    expect(cancel).not.toHaveBeenCalled();
  });

  it.each(["IN_PROGRESS", "STARTED", "IN_CARE"])(
    "200 canceled=false with %s (a visit under way) is IN_CARE, nothing written",
    async (status) => {
      const { service, calls } = harness();
      cancel.mockResolvedValueOnce({
        outcome: "ENDED",
        consultation_code: "PA-OWN-1",
        status,
        canceled: false,
      });
      await expect(
        cancelOpenEmergencySession({ service, config, cancel }, scope),
      ).resolves.toMatchObject({ outcome: "IN_CARE", providerInvoked: true });
      expect(calls.map((call) => call.name)).toEqual([
        "eva_clinic_emergency_session_cancel_target",
      ]);
    },
  );

  it("200 canceled=false with an unknown waiting status is not IN_CARE: history proof only", async () => {
    const { service, calls } = harness();
    cancel.mockResolvedValueOnce({
      outcome: "ENDED",
      consultation_code: "PA-OWN-1",
      status: "WAITING",
      canceled: false,
    });
    const result = await cancelOpenEmergencySession(
      { service, config, cancel, fetcher: historyFetcher([]) },
      scope,
    );
    expect(result.outcome).toBe("NOT_CONFIRMED");
    expect(calls).toHaveLength(1);
  });

  it.each(["feature_disabled", "trial_not_cancelable"])(
    "target refused with %s: UNAVAILABLE, provider never called",
    async (reason) => {
      const { service } = harness({
        eva_clinic_emergency_session_cancel_target: async () => ({
          data: { target: null, reason },
          error: null,
        }),
      });
      await expect(
        cancelOpenEmergencySession({ service, config, cancel }, scope),
      ).resolves.toMatchObject({ outcome: "UNAVAILABLE", reason, providerInvoked: false });
      expect(cancel).not.toHaveBeenCalled();
    },
  );

  it("a TRIAL session returned by the target is still refused (defense in depth)", async () => {
    const { service } = harness({
      eva_clinic_emergency_session_cancel_target: async () => ({
        data: { target: { ...target, accessKind: "TRIAL" } },
        error: null,
      }),
    });
    await expect(
      cancelOpenEmergencySession({ service, config, cancel }, scope),
    ).resolves.toMatchObject({ outcome: "UNAVAILABLE", reason: "trial_not_cancelable" });
    expect(cancel).not.toHaveBeenCalled();
  });

  it("passes newVisitAvailable=false through and never promises it on a replay", async () => {
    cancel.mockResolvedValue({
      outcome: "ENDED",
      consultation_code: "PA-OWN-1",
      status: "ABANDONED",
      canceled: true,
    });
    const noUseLeft = harness({
      eva_clinic_emergency_session_cancel_close: async () => ({
        data: { attemptId, status: "CANCELED", alreadyClosed: false, newVisitAvailable: false },
        error: null,
      }),
    });
    const first = await cancelOpenEmergencySession(
      { service: noUseLeft.service, config, cancel },
      scope,
    );
    expect(first).toMatchObject({ outcome: "CANCELED", newVisitAvailable: false });
    const replay = harness({
      eva_clinic_emergency_session_cancel_close: async () => ({
        data: { attemptId, status: "CANCELED", alreadyClosed: true, newVisitAvailable: true },
        error: null,
      }),
    });
    const second = await cancelOpenEmergencySession(
      { service: replay.service, config, cancel },
      scope,
    );
    expect(second).toMatchObject({ outcome: "CANCELED", newVisitAvailable: false });
  });

  it("availability: true only for a PAID open session, read-only", async () => {
    const { service, calls } = harness();
    await expect(emergencyCancelAvailability({ service, config }, scope)).resolves.toEqual({
      available: true,
      reason: "cancel_available",
    });
    expect(calls.map((call) => call.name)).toEqual(["eva_clinic_emergency_session_cancel_target"]);
    for (const answer of [
      { data: { target: null, reason: "feature_disabled" }, error: null },
      { data: { target: { ...target, accessKind: "TRIAL" } }, error: null },
      {
        data: { target: { ...target, clientId: "44444444-4444-4444-8444-444444444444" } },
        error: null,
      },
    ]) {
      const other = harness({ eva_clinic_emergency_session_cancel_target: async () => answer });
      const status = await emergencyCancelAvailability({ service: other.service, config }, scope);
      expect(status.available).toBe(false);
    }
    expect(cancel).not.toHaveBeenCalled();
  });
});
