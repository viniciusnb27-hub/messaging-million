// Pure policy for the daily cold-dispatch ramp. The caller supplies observed
// counters so this module can be used by the scheduler and tested without I/O.

export const DAILY_DISPATCH_RAMP = {
  startingColdTarget: 1_000,
  growthFactor: 1.2,
  maxBlockedRate: 0.02,
  minReplyRate: 0.08,
  minimumMatureDeliveries: 100,
  hotCapacityReserve: 0.3,
  operationalReserve: 0.1,
  hotLeadSlaMs: 10_000,
  chipLimits: {
    dispatches: 140,
    replies: 40,
    otps: 20,
  },
} as const;

export type DailyRampMetrics = {
  blockedAttempts: number;
  coldAttempts: number;
  uniqueReplies: number;
  matureDelivered: number;
  stuckPriorityItems: number;
};

export type DailyRampDecision = {
  eligibleToIncrease: boolean;
  nextColdTarget: number;
  blockedRate: number | null;
  replyRate: number | null;
  reason:
    | "first_day"
    | "sample_insufficient"
    | "blocked_rate"
    | "reply_rate"
    | "priority_queue"
    | "increase";
};

function finiteCount(value: number): number {
  return Number.isFinite(value) ? Math.max(0, Math.floor(value)) : 0;
}

/**
 * Advances the cold-send target only when all three strict quality gates pass
 * on a mature cohort. The 100-delivery floor prevents small samples from
 * authorizing an increase.
 */
export function decideDailyRamp(
  currentColdTarget: number | null | undefined,
  metrics: DailyRampMetrics,
): DailyRampDecision {
  const current = finiteCount(currentColdTarget ?? DAILY_DISPATCH_RAMP.startingColdTarget);
  if (!currentColdTarget || current === 0) {
    return {
      eligibleToIncrease: false,
      nextColdTarget: DAILY_DISPATCH_RAMP.startingColdTarget,
      blockedRate: null,
      replyRate: null,
      reason: "first_day",
    };
  }

  const attempts = finiteCount(metrics.coldAttempts);
  const matureDelivered = finiteCount(metrics.matureDelivered);
  const blocked = Math.min(finiteCount(metrics.blockedAttempts), attempts);
  const replies = Math.min(finiteCount(metrics.uniqueReplies), matureDelivered);
  const blockedRate = attempts > 0 ? blocked / attempts : null;
  const replyRate = matureDelivered > 0 ? replies / matureDelivered : null;

  let reason: DailyRampDecision["reason"] = "increase";
  if (matureDelivered < DAILY_DISPATCH_RAMP.minimumMatureDeliveries || attempts === 0) {
    reason = "sample_insufficient";
  } else if (blockedRate === null || blockedRate >= DAILY_DISPATCH_RAMP.maxBlockedRate) {
    reason = "blocked_rate";
  } else if (replyRate === null || replyRate <= DAILY_DISPATCH_RAMP.minReplyRate) {
    reason = "reply_rate";
  } else if (finiteCount(metrics.stuckPriorityItems) > 0) {
    reason = "priority_queue";
  }

  const eligibleToIncrease = reason === "increase";
  return {
    eligibleToIncrease,
    nextColdTarget: eligibleToIncrease
      ? Math.round(current * DAILY_DISPATCH_RAMP.growthFactor)
      : current,
    blockedRate,
    replyRate,
    reason,
  };
}

export type ChipUsage = {
  chipId: string;
  eligible: boolean;
  dispatchesSent: number;
  hotLeadDispatchesSent: number;
  replies: number;
  otps: number;
};

export type ChipCapacity = {
  chipId: string;
  eligible: boolean;
  dispatchesRemaining: number;
  hotLeadReserveRemaining: number;
  repliesRemaining: number;
  otpsRemaining: number;
  coldDispatchesRemaining: number;
};

/**
 * Keeps cold traffic inside the per-chip hard caps and leaves 30% of the
 * dispatch budget for hot site/ad leads plus a 10% operational reserve.
 * OTPs consume dispatch capacity as well as their separate OTP quota.
 */
export function chipCapacity(usage: ChipUsage): ChipCapacity {
  const limits = DAILY_DISPATCH_RAMP.chipLimits;
  const dispatchesSent = finiteCount(usage.dispatchesSent);
  const hotLeadDispatchesSent = finiteCount(usage.hotLeadDispatchesSent);
  const replies = finiteCount(usage.replies);
  const otps = finiteCount(usage.otps);
  const hotReserve = Math.floor(limits.dispatches * DAILY_DISPATCH_RAMP.hotCapacityReserve);
  const operationalReserve = Math.floor(limits.dispatches * DAILY_DISPATCH_RAMP.operationalReserve);
  const maxColdCapacity = limits.dispatches - hotReserve - operationalReserve;
  const hotReserveRemaining = Math.max(0, hotReserve - hotLeadDispatchesSent);
  const dispatchesRemaining = Math.max(0, limits.dispatches - dispatchesSent);
  const sharedCapacity = Math.max(
    0,
    dispatchesRemaining - hotReserveRemaining - operationalReserve,
  );

  return {
    chipId: usage.chipId,
    eligible: usage.eligible,
    dispatchesRemaining,
    hotLeadReserveRemaining: hotReserveRemaining,
    repliesRemaining: Math.max(0, limits.replies - replies),
    otpsRemaining: Math.min(Math.max(0, limits.otps - otps), dispatchesRemaining),
    coldDispatchesRemaining: usage.eligible ? Math.min(maxColdCapacity, sharedCapacity) : 0,
  };
}

/** Stable least-relative-use assignment order for prioritized site/ad leads. */
export function rankChipsForHotLeads(chips: readonly ChipUsage[]): ChipUsage[] {
  const utilization = (chip: ChipUsage) =>
    Math.max(
      finiteCount(chip.dispatchesSent) / DAILY_DISPATCH_RAMP.chipLimits.dispatches,
      finiteCount(chip.replies) / DAILY_DISPATCH_RAMP.chipLimits.replies,
      finiteCount(chip.otps) / DAILY_DISPATCH_RAMP.chipLimits.otps,
    );

  return chips
    .filter((chip) => chip.eligible)
    .slice()
    .sort((left, right) => {
      const difference = utilization(left) - utilization(right);
      return difference || left.chipId.localeCompare(right.chipId);
    });
}

export type HotQueueState = {
  pendingCount: number;
  oldestPendingAgeMs: number;
};

export function hotQueueIsStalled(queue: HotQueueState): boolean {
  return (
    finiteCount(queue.pendingCount) > 0 &&
    Math.max(0, queue.oldestPendingAgeMs) >= DAILY_DISPATCH_RAMP.hotLeadSlaMs
  );
}

/** Cold batches yield to any queued hot lead while the 10-second SLA runs. */
export function coldDispatchMayRun(
  flagEnabled: boolean,
  queue: HotQueueState,
  remainingColdCapacity: number,
): boolean {
  if (!flagEnabled) return true;
  return (
    finiteCount(queue.pendingCount) === 0 &&
    !hotQueueIsStalled(queue) &&
    finiteCount(remainingColdCapacity) > 0
  );
}
