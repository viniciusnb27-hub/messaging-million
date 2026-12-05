export const COMMISSION_STATES = [
  "ESTIMATED",
  "PROVISIONED",
  "APPROVED",
  "SCHEDULED",
  "PAID",
  "HELD",
  "ADJUSTED",
] as const;

export type CommissionState = (typeof COMMISSION_STATES)[number];

export type FinancePolicy = {
  id: string;
  version: string;
  effectiveFrom: string;
  effectiveTo?: string;
};

export type CommissionRecord = {
  id: string;
  sellerId: string;
  amountCents: number;
  state: CommissionState;
  policy: FinancePolicy;
  occurredAt: string;
  reconciledAt?: string;
};

export type Reconciliation = {
  commissionId: string;
  reference: string;
  reconciledAt: string;
  matchesAmount: boolean;
  matchesReference: boolean;
};

export type ContractResult<T> =
  | { ok: true; value: T }
  | { ok: false; reason: FinanceContractError };

export type FinanceContractError =
  | "invalid_amount"
  | "invalid_date"
  | "policy_not_effective"
  | "policy_window_invalid"
  | "invalid_transition"
  | "reconciliation_required"
  | "reconciliation_mismatch"
  | "payout_not_allowed";

const TRANSITIONS: Readonly<Record<CommissionState, readonly CommissionState[]>> = {
  ESTIMATED: ["PROVISIONED", "ADJUSTED", "HELD"],
  PROVISIONED: ["APPROVED", "ADJUSTED", "HELD"],
  APPROVED: ["SCHEDULED", "ADJUSTED", "HELD"],
  SCHEDULED: ["PAID", "ADJUSTED", "HELD"],
  PAID: ["ADJUSTED"],
  HELD: ["ADJUSTED", "PROVISIONED"],
  ADJUSTED: ["PROVISIONED", "HELD"],
};

const isDate = (value: string) => !Number.isNaN(Date.parse(value));

export function validatePolicy(policy: FinancePolicy): ContractResult<FinancePolicy> {
  if (!policy.id || !policy.version || !isDate(policy.effectiveFrom)) {
    return { ok: false, reason: "policy_window_invalid" };
  }
  if (
    policy.effectiveTo &&
    (!isDate(policy.effectiveTo) || policy.effectiveTo < policy.effectiveFrom)
  ) {
    return { ok: false, reason: "policy_window_invalid" };
  }
  return { ok: true, value: policy };
}

export function createCommission(
  input: Omit<CommissionRecord, "state"> & { state?: CommissionState },
): ContractResult<CommissionRecord> {
  if (!Number.isInteger(input.amountCents) || input.amountCents <= 0) {
    return { ok: false, reason: "invalid_amount" };
  }
  if (!isDate(input.occurredAt)) return { ok: false, reason: "invalid_date" };
  const policy = validatePolicy(input.policy);
  if (!policy.ok) return policy;
  if (
    input.occurredAt < policy.value.effectiveFrom ||
    (policy.value.effectiveTo && input.occurredAt >= policy.value.effectiveTo)
  ) {
    return { ok: false, reason: "policy_not_effective" };
  }
  return { ok: true, value: { ...input, state: input.state ?? "ESTIMATED" } };
}

export function transitionCommission(
  record: CommissionRecord,
  next: CommissionState,
): ContractResult<CommissionRecord> {
  if (!TRANSITIONS[record.state].includes(next)) return { ok: false, reason: "invalid_transition" };
  return { ok: true, value: { ...record, state: next } };
}

export function reconcileCommission(
  record: CommissionRecord,
  reconciliation: Reconciliation,
): ContractResult<CommissionRecord> {
  if (
    reconciliation.commissionId !== record.id ||
    !reconciliation.reference ||
    !reconciliation.matchesAmount ||
    !reconciliation.matchesReference ||
    !isDate(reconciliation.reconciledAt)
  ) {
    return { ok: false, reason: "reconciliation_mismatch" };
  }
  return { ok: true, value: { ...record, reconciledAt: reconciliation.reconciledAt } };
}

export function authorizePayout(record: CommissionRecord): ContractResult<CommissionRecord> {
  if (record.state !== "SCHEDULED" || !record.reconciledAt) {
    return {
      ok: false,
      reason: record.state === "SCHEDULED" ? "reconciliation_required" : "payout_not_allowed",
    };
  }
  return transitionCommission(record, "PAID");
}

export function allowedCommissionTransitions(state: CommissionState): readonly CommissionState[] {
  return TRANSITIONS[state];
}
