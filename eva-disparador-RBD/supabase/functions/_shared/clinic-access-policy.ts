export type ClinicAccessScope = {
  empresaId: string;
  productId: string;
  beneficiaryClientId: string;
};
export type ClinicTrialState = "UNUSED" | "RESERVED" | "CONSUMED";
export type ClinicPaymentEvidence =
  | "NONE"
  | "PENDING"
  | "CONFIRMED"
  | "RECEIVED"
  | "REFUNDED"
  | "CHARGEBACK";
export type ClinicActiveSession = { scope: ClinicAccessScope; status: string };
export type ClinicPaymentRecord = {
  scope: ClinicAccessScope;
  status: ClinicPaymentEvidence | string;
};
export type ClinicPaidEntitlement = {
  scope: ClinicAccessScope;
  status: string;
  validNow: boolean;
  remainingUses: number | null;
};

export type ClinicAccessPolicyInput = {
  scope: ClinicAccessScope;
  /** Trusted server-derived record, never browser authorization input. */
  ownActiveSession: ClinicActiveSession | null;
  trialState: ClinicTrialState | string;
  /** Trusted server-derived record, never browser payment evidence. */
  payment: ClinicPaymentRecord | null;
  paidEntitlement: ClinicPaidEntitlement | null;
};

export type ClinicAccessDecision =
  | { decision: "REUSE_ACTIVE_SESSION"; reason: "OWN_ACTIVE_SESSION" }
  | { decision: "REQUIRE_ATOMIC_TRIAL_CLAIM"; reason: "TRIAL_UNUSED"; atomicClaimRequired: true }
  | {
      decision: "ALLOW_PAID_ACCESS";
      reason: "PAYMENT_RECEIVED_AND_ENTITLED";
      atomicQuotaClaimRequired: true;
    }
  | { decision: "PENDING"; reason: "TRIAL_RESERVATION_PENDING" }
  | {
      decision: "DENY";
      reason:
        | "INVALID_SCOPE"
        | "SESSION_SCOPE_MISMATCH"
        | "SESSION_NOT_ACTIVE"
        | "TRIAL_STATE_UNKNOWN"
        | "PAYMENT_SCOPE_MISMATCH"
        | "PAYMENT_NOT_RECEIVED"
        | "PAYMENT_REVERSED"
        | "PAID_ENTITLEMENT_SCOPE_MISMATCH"
        | "PAID_ENTITLEMENT_INACTIVE"
        | "PAID_ENTITLEMENT_QUOTA_UNAVAILABLE";
    };

const sameScope = (a: ClinicAccessScope, b: ClinicAccessScope) =>
  a.empresaId === b.empresaId &&
  a.productId === b.productId &&
  a.beneficiaryClientId === b.beneficiaryClientId;
const validScope = (scope: ClinicAccessScope) =>
  [scope.empresaId, scope.productId, scope.beneficiaryClientId].every(
    (value) =>
      typeof value === "string" &&
      value.length > 0 &&
      value.length <= 200 &&
      !/\s|\p{Cc}/u.test(value),
  );

function entitlementDecision(value: ClinicPaidEntitlement | null):
  | { available: true }
  | {
      available: false;
      reason: "PAID_ENTITLEMENT_INACTIVE" | "PAID_ENTITLEMENT_QUOTA_UNAVAILABLE";
    } {
  if (!value || value.status !== "ACTIVE" || value.validNow !== true)
    return { available: false, reason: "PAID_ENTITLEMENT_INACTIVE" };
  if (
    value.remainingUses !== null &&
    (!Number.isSafeInteger(value.remainingUses) || value.remainingUses <= 0)
  )
    return { available: false, reason: "PAID_ENTITLEMENT_QUOTA_UNAVAILABLE" };
  return { available: true };
}

function paidAccessDecision(
  scope: ClinicAccessScope,
  payment: ClinicPaymentRecord | null,
  paidEntitlement: ClinicPaidEntitlement | null,
): ClinicAccessDecision | null {
  // No payment evidence and no entitlement is the only case that leaves an
  // unused trial available. Any partial or malformed paid evidence must fail
  // closed instead of falling through to the free trial.
  if (!payment && !paidEntitlement) return null;
  if (payment?.status === "NONE" && !paidEntitlement) {
    if (!validScope(payment.scope) || !sameScope(scope, payment.scope))
      return { decision: "DENY", reason: "PAYMENT_SCOPE_MISMATCH" };
    return null;
  }
  if (!payment || !validScope(payment.scope) || !sameScope(scope, payment.scope))
    return { decision: "DENY", reason: "PAYMENT_SCOPE_MISMATCH" };
  if (payment.status === "REFUNDED" || payment.status === "CHARGEBACK")
    return { decision: "DENY", reason: "PAYMENT_REVERSED" };
  if (payment.status !== "RECEIVED") return { decision: "DENY", reason: "PAYMENT_NOT_RECEIVED" };
  if (
    paidEntitlement &&
    (!validScope(paidEntitlement.scope) || !sameScope(scope, paidEntitlement.scope))
  )
    return { decision: "DENY", reason: "PAID_ENTITLEMENT_SCOPE_MISMATCH" };
  const entitlement = entitlementDecision(paidEntitlement);
  if (!entitlement.available) return { decision: "DENY", reason: entitlement.reason };
  return {
    decision: "ALLOW_PAID_ACCESS",
    reason: "PAYMENT_RECEIVED_AND_ENTITLED",
    atomicQuotaClaimRequired: true,
  };
}

/** Pure policy: callers must atomically claim trial or paid quota in the database. */
export function decideClinicAccess(input: ClinicAccessPolicyInput): ClinicAccessDecision {
  if (!validScope(input.scope)) return { decision: "DENY", reason: "INVALID_SCOPE" };
  if (input.ownActiveSession) {
    if (
      !validScope(input.ownActiveSession.scope) ||
      !sameScope(input.scope, input.ownActiveSession.scope)
    )
      return { decision: "DENY", reason: "SESSION_SCOPE_MISMATCH" };
    if (input.ownActiveSession.status !== "ACTIVE")
      return { decision: "DENY", reason: "SESSION_NOT_ACTIVE" };
    return { decision: "REUSE_ACTIVE_SESSION", reason: "OWN_ACTIVE_SESSION" };
  }
  if (input.trialState === "RESERVED")
    return { decision: "PENDING", reason: "TRIAL_RESERVATION_PENDING" };
  if (input.trialState === "UNUSED") {
    const paid = paidAccessDecision(input.scope, input.payment, input.paidEntitlement);
    return (
      paid ?? {
        decision: "REQUIRE_ATOMIC_TRIAL_CLAIM",
        reason: "TRIAL_UNUSED",
        atomicClaimRequired: true,
      }
    );
  }
  if (input.trialState !== "CONSUMED") return { decision: "DENY", reason: "TRIAL_STATE_UNKNOWN" };
  return (
    paidAccessDecision(input.scope, input.payment, input.paidEntitlement) ?? {
      decision: "DENY",
      reason: "PAYMENT_SCOPE_MISMATCH",
    }
  );
}
