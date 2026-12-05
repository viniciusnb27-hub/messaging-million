export type GuardResult = { allowed: boolean; reason: string };

export function validateTrial(input: {
  consultationCount: number;
  offerSourceApproved: boolean;
}): GuardResult {
  if (!input.offerSourceApproved)
    return { allowed: false, reason: "trial_offer_source_not_approved" };
  if (input.consultationCount >= 1) return { allowed: false, reason: "trial_pa_limit_reached" };
  return { allowed: true, reason: "trial_pa_available" };
}

export function validateStandaloneConsultation(input: { prepaid: boolean }): GuardResult {
  return input.prepaid
    ? { allowed: true, reason: "standalone_prepaid" }
    : { allowed: false, reason: "standalone_requires_prepaid" };
}

export function validateCheckout(input: Record<string, unknown>): GuardResult {
  const required = [
    "offerId",
    "customerId",
    "productId",
    "empresaId",
    "legalEntityId",
    "amountCents",
    "purpose",
    "idempotencyKey",
  ];
  const missing = required.filter(
    (key) => input[key] === undefined || input[key] === null || input[key] === "",
  );
  return missing.length
    ? { allowed: false, reason: `checkout_missing:${missing.join(",")}` }
    : { allowed: true, reason: "checkout_prerequisites_complete" };
}

export function validatePaymentConfirmation(input: { reconciledReceipt: boolean }): GuardResult {
  return input.reconciledReceipt
    ? { allowed: true, reason: "receipt_reconciled" }
    : { allowed: false, reason: "receipt_reconciliation_required" };
}

/** Finance remains internal-only: reconciliation may create an accrual, never a payout. */
export function validateSalesCommission(input: {
  reconciledPayment: boolean;
  externalEffectGo: boolean;
}): GuardResult {
  if (!input.reconciledPayment)
    return { allowed: false, reason: "commission_receipt_reconciliation_required" };
  if (input.externalEffectGo)
    return { allowed: false, reason: "commission_external_effects_disabled" };
  return { allowed: true, reason: "commission_internal_accrual_only" };
}

export function validateDistributionClose(input: {
  closeReconciled: boolean;
  taxReserveReady: boolean;
  debtReserveReady: boolean;
  makerCheckerApproved: boolean;
  externalEffectGo: boolean;
}): GuardResult {
  if (!input.closeReconciled)
    return { allowed: false, reason: "distribution_close_reconciliation_required" };
  if (!input.taxReserveReady)
    return { allowed: false, reason: "distribution_tax_reserve_required" };
  if (!input.debtReserveReady)
    return { allowed: false, reason: "distribution_debt_reserve_required" };
  if (!input.makerCheckerApproved)
    return { allowed: false, reason: "distribution_maker_checker_required" };
  if (input.externalEffectGo)
    return { allowed: false, reason: "distribution_external_effects_disabled" };
  return { allowed: true, reason: "distribution_internal_posting_only" };
}

export function validateEquitySplit(input: {
  edersonPercent: number;
  danielPercent: number;
}): GuardResult {
  return input.edersonPercent === 75 && input.danielPercent === 25
    ? { allowed: true, reason: "equity_split_75_25" }
    : { allowed: false, reason: "equity_split_source_mismatch" };
}

export function validateDebtOrigins(input: {
  totalCents: number;
  michaelCents: number;
  otherOriginCents: number;
  externalEffectGo: boolean;
}): GuardResult {
  if (
    input.totalCents !== 1000000 ||
    input.michaelCents !== 500000 ||
    input.otherOriginCents !== 500000
  )
    return { allowed: false, reason: "debt_origin_source_mismatch" };
  return input.externalEffectGo
    ? { allowed: false, reason: "debt_external_effects_disabled" }
    : { allowed: true, reason: "debt_internal_register_only" };
}

export function validateTaxBase(input: {
  sourceApproved: boolean;
  externalEffectGo: boolean;
}): GuardResult {
  if (!input.sourceApproved) return { allowed: false, reason: "tax_base_source_pending" };
  return input.externalEffectGo
    ? { allowed: false, reason: "tax_external_effects_disabled" }
    : { allowed: true, reason: "tax_internal_accrual_only" };
}

export function validateBusinessFinancing(input: {
  amountCents: number;
  sourceApproved: boolean;
  makerCheckerApproved: boolean;
  externalEffectGo: boolean;
}): GuardResult {
  if (input.amountCents !== 4000000)
    return { allowed: false, reason: "financing_amount_source_mismatch" };
  if (!input.sourceApproved) return { allowed: false, reason: "financing_source_pending" };
  if (!input.makerCheckerApproved)
    return { allowed: false, reason: "financing_maker_checker_required" };
  return input.externalEffectGo
    ? { allowed: false, reason: "financing_external_effects_disabled" }
    : { allowed: true, reason: "financing_internal_scenario_only" };
}

export function validateSellerApproval(input: {
  requestedBy: string;
  approvedBy: string | null;
  status: "pending" | "approved";
}): GuardResult {
  if (input.requestedBy === input.approvedBy)
    return { allowed: false, reason: "seller_self_approval_forbidden" };
  return input.status === "approved"
    ? { allowed: true, reason: "seller_approval_present" }
    : { allowed: false, reason: "seller_approval_required" };
}

export function selectRoundRobinSeller(
  sellers: readonly { id: string; active: boolean; capacityAvailable: boolean }[],
  cursor = 0,
): string | null {
  const eligible = sellers.filter((seller) => seller.active && seller.capacityAvailable);
  return eligible.length ? eligible[cursor % eligible.length].id : null;
}

export function validateSellerCycle(input: {
  regime: "PJ" | "CLT";
  closeDay: string;
  payDay: string;
}): GuardResult {
  const expected =
    input.regime === "PJ" ? ["MONDAY", "WEDNESDAY"] : ["MONTH_END", "FIFTH_BUSINESS_DAY"];
  return input.closeDay === expected[0] && input.payDay === expected[1]
    ? { allowed: true, reason: "seller_cycle_valid" }
    : { allowed: false, reason: "seller_cycle_invalid" };
}

export function isCadenceDue(input: {
  event: "D1" | "D7" | "D30" | "QUARTERLY";
  elapsedDays: number;
}): boolean {
  return (
    ({ D1: 1, D7: 7, D30: 30, QUARTERLY: 90 }[input.event] ?? Number.POSITIVE_INFINITY) <=
    input.elapsedDays
  );
}

export function createExpansionOpportunity(input: {
  existingOpportunityId: string | null;
  expansionRequested: boolean;
}): { created: boolean; opportunityId: string | null } {
  return input.expansionRequested
    ? { created: true, opportunityId: `expansion:${input.existingOpportunityId ?? "new"}` }
    : { created: false, opportunityId: null };
}

export function validateDispatch(input: {
  effectGo: boolean;
  deliveryStatus: "UNKNOWN" | "DELIVERED" | "FAILED";
  provider: string | null;
}): GuardResult {
  if (!input.effectGo) return { allowed: false, reason: "dispatch_go_required" };
  if (input.deliveryStatus === "UNKNOWN")
    return { allowed: false, reason: "delivery_unknown_no_blind_retry" };
  if (!input.provider) return { allowed: false, reason: "provider_required" };
  return { allowed: true, reason: "dispatch_reconciled" };
}

export function dedupeInternalNotification(input: {
  key: string;
  seenKeys: ReadonlySet<string>;
}): GuardResult {
  return input.seenKeys.has(input.key)
    ? { allowed: false, reason: "notification_duplicate" }
    : { allowed: true, reason: "notification_actionable" };
}
