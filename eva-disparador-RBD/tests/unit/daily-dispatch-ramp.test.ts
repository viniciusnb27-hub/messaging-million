import { describe, expect, it } from "vitest";
import {
  chipCapacity,
  coldDispatchMayRun,
  DAILY_DISPATCH_RAMP,
  decideDailyRamp,
  hotQueueIsStalled,
  rankChipsForHotLeads,
} from "../../supabase/functions/_shared/dailyDispatchRamp";

describe("rampa diária de disparos frios", () => {
  it("começa em 1.000 e só aumenta 20% depois de amostra madura aprovada", () => {
    expect(
      decideDailyRamp(null, {
        blockedAttempts: 0,
        coldAttempts: 0,
        uniqueReplies: 0,
        matureDelivered: 0,
        stuckPriorityItems: 0,
      }),
    ).toMatchObject({ nextColdTarget: 1_000, reason: "first_day" });

    expect(
      decideDailyRamp(1_000, {
        blockedAttempts: 1,
        coldAttempts: 100,
        uniqueReplies: 9,
        matureDelivered: 100,
        stuckPriorityItems: 0,
      }),
    ).toMatchObject({ eligibleToIncrease: true, nextColdTarget: 1_200, reason: "increase" });
  });

  it("congela com amostra pequena, bloqueio de 2%, resposta de 8% ou fila parada", () => {
    const base = {
      blockedAttempts: 1,
      coldAttempts: 100,
      uniqueReplies: 9,
      matureDelivered: 100,
      stuckPriorityItems: 0,
    };
    expect(decideDailyRamp(1_000, { ...base, matureDelivered: 99 }).reason).toBe(
      "sample_insufficient",
    );
    expect(decideDailyRamp(1_000, { ...base, blockedAttempts: 2 }).reason).toBe("blocked_rate");
    expect(decideDailyRamp(1_000, { ...base, uniqueReplies: 8 }).reason).toBe("reply_rate");
    expect(decideDailyRamp(1_000, { ...base, stuckPriorityItems: 1 }).reason).toBe(
      "priority_queue",
    );
  });
});

describe("capacidade por chip e prioridade de lead quente", () => {
  it("reserva 30% para leads quentes e 10% para operação dentro dos 140 disparos", () => {
    const capacity = chipCapacity({
      chipId: "chip-1",
      eligible: true,
      dispatchesSent: 0,
      hotLeadDispatchesSent: 0,
      replies: 0,
      otps: 0,
    });
    expect(capacity).toMatchObject({
      dispatchesRemaining: 140,
      hotLeadReserveRemaining: 42,
      repliesRemaining: 40,
      otpsRemaining: 20,
      coldDispatchesRemaining: 84,
    });
  });

  it("contabiliza OTP no teto total e nunca libera capacidade fria acima dos limites", () => {
    const capacity = chipCapacity({
      chipId: "chip-1",
      eligible: true,
      dispatchesSent: 100,
      hotLeadDispatchesSent: 10,
      replies: 39,
      otps: 18,
    });
    expect(capacity.dispatchesRemaining).toBe(40);
    expect(capacity.hotLeadReserveRemaining).toBe(32);
    expect(capacity.repliesRemaining).toBe(1);
    expect(capacity.otpsRemaining).toBe(2);
    expect(capacity.coldDispatchesRemaining).toBe(0);
  });

  it("distribui leads quentes entre chips elegíveis pelo menor uso relativo", () => {
    const chips = rankChipsForHotLeads([
      {
        chipId: "c",
        eligible: false,
        dispatchesSent: 0,
        hotLeadDispatchesSent: 0,
        replies: 0,
        otps: 0,
      },
      {
        chipId: "b",
        eligible: true,
        dispatchesSent: 70,
        hotLeadDispatchesSent: 0,
        replies: 0,
        otps: 0,
      },
      {
        chipId: "a",
        eligible: true,
        dispatchesSent: 20,
        hotLeadDispatchesSent: 0,
        replies: 0,
        otps: 0,
      },
    ]);
    expect(chips.map(({ chipId }) => chipId)).toEqual(["a", "b"]);
  });

  it("pausa o frio enquanto existe lead quente na fila e considera 10 s o limite do SLA", () => {
    expect(hotQueueIsStalled({ pendingCount: 1, oldestPendingAgeMs: 9_999 })).toBe(false);
    expect(hotQueueIsStalled({ pendingCount: 1, oldestPendingAgeMs: 10_000 })).toBe(true);
    expect(coldDispatchMayRun(true, { pendingCount: 1, oldestPendingAgeMs: 500 }, 100)).toBe(false);
    expect(coldDispatchMayRun(true, { pendingCount: 0, oldestPendingAgeMs: 0 }, 84)).toBe(true);
    expect(coldDispatchMayRun(true, { pendingCount: 0, oldestPendingAgeMs: 0 }, 0)).toBe(false);
    expect(coldDispatchMayRun(false, { pendingCount: 1, oldestPendingAgeMs: 20_000 }, 0)).toBe(
      true,
    );
    expect(DAILY_DISPATCH_RAMP.hotLeadSlaMs).toBe(10_000);
  });
});
