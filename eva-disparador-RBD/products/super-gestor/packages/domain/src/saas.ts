import type { MoneyCents } from "./types.js";

export const TENANT_LIFECYCLE_STATES = [
  "LEAD",
  "TRIAL",
  "ONBOARDING",
  "PILOT",
  "ACTIVE",
  "PAST_DUE",
  "SUSPENDED",
  "CANCELLING",
  "EXPORTED",
  "CLOSED",
] as const;
export type TenantLifecycleState = (typeof TENANT_LIFECYCLE_STATES)[number];

const allowedTransitions: Record<TenantLifecycleState, readonly TenantLifecycleState[]> = {
  LEAD: ["TRIAL", "ONBOARDING", "CLOSED"],
  TRIAL: ["ONBOARDING", "ACTIVE", "CLOSED"],
  ONBOARDING: ["PILOT", "ACTIVE", "CLOSED"],
  PILOT: ["ACTIVE", "SUSPENDED", "CLOSED"],
  ACTIVE: ["PAST_DUE", "SUSPENDED", "CANCELLING"],
  PAST_DUE: ["ACTIVE", "SUSPENDED", "CANCELLING"],
  SUSPENDED: ["ACTIVE", "CANCELLING", "CLOSED"],
  CANCELLING: ["ACTIVE", "EXPORTED", "CLOSED"],
  EXPORTED: ["CLOSED"],
  CLOSED: [],
};

export function assertTenantLifecycleTransition(
  from: TenantLifecycleState,
  to: TenantLifecycleState,
): void {
  if (!allowedTransitions[from].includes(to)) {
    throw new Error(`Invalid tenant lifecycle transition: ${from} -> ${to}.`);
  }
}

export interface UsagePriceTier {
  upTo: number | null;
  unitAmountCents: MoneyCents;
}

export function calculateTieredUsageCharge(
  quantity: number,
  tiers: readonly UsagePriceTier[],
): MoneyCents {
  if (!Number.isSafeInteger(quantity) || quantity < 0)
    throw new Error("Usage quantity must be a non-negative integer.");
  if (tiers.length === 0) return 0n;
  let remaining = quantity;
  let previousLimit = 0;
  let total = 0n;
  for (const tier of tiers) {
    const capacity = tier.upTo === null ? remaining : Math.max(0, tier.upTo - previousLimit);
    const used = Math.min(remaining, capacity);
    total += BigInt(used) * tier.unitAmountCents;
    remaining -= used;
    if (tier.upTo !== null) previousLimit = tier.upTo;
    if (remaining === 0) break;
  }
  if (remaining > 0) throw new Error("Usage exceeds configured pricing tiers.");
  return total;
}
