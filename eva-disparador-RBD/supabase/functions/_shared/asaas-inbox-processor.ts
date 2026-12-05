import type { NormalizedAsaasPaymentEvent } from "./asaas-payment-event.ts";

export type CanonicalAsaasPaymentCorrelation = {
  empresaId: string;
  paymentId: string;
  externalChargeId: string;
  grossAmountCents: number;
  productKey: string;
};

export type AsaasInboxClassification =
  | { state: "ELIGIBLE_TO_RECONCILE"; reason: "received_and_correlation_exact" }
  | { state: "OBSERVED"; reason: "confirmed_not_eligible" | "event_not_payment_received" }
  | { state: "HOLD"; reason: "review_required" }
  | {
      state: "NO_CANONICAL_CORRELATION";
      reason: "missing_or_invalid" | "empresa_mismatch" | "payment_mismatch" | "amount_mismatch";
    };

const uuid = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

function identifier(value: unknown): value is string {
  return (
    typeof value === "string" &&
    value.length > 0 &&
    value.length <= 255 &&
    !/\s|\p{Cc}/u.test(value)
  );
}

function validCorrelation(
  value: CanonicalAsaasPaymentCorrelation | null | undefined,
): value is CanonicalAsaasPaymentCorrelation {
  return Boolean(
    value &&
    uuid.test(value.empresaId) &&
    identifier(value.paymentId) &&
    identifier(value.externalChargeId) &&
    identifier(value.productKey) &&
    Number.isSafeInteger(value.grossAmountCents) &&
    value.grossAmountCents > 0,
  );
}

/**
 * Pure pre-command classifier. A later service-only worker must atomically
 * claim the inbox row and invoke a separately approved ledger command.
 */
export function classifyAsaasInboxEvent(input: {
  empresaId: string;
  event: NormalizedAsaasPaymentEvent;
  correlation: CanonicalAsaasPaymentCorrelation | null | undefined;
}): AsaasInboxClassification {
  const { empresaId, event, correlation } = input;
  if (event.category === "REVIEW_REQUIRED") return { state: "HOLD", reason: "review_required" };
  if (event.category === "CONFIRMED")
    return { state: "OBSERVED", reason: "confirmed_not_eligible" };
  if (event.category !== "RECEIVED" || event.eventType !== "PAYMENT_RECEIVED") {
    return { state: "OBSERVED", reason: "event_not_payment_received" };
  }
  if (!validCorrelation(correlation) || !uuid.test(empresaId)) {
    return { state: "NO_CANONICAL_CORRELATION", reason: "missing_or_invalid" };
  }
  if (correlation.empresaId !== empresaId) {
    return { state: "NO_CANONICAL_CORRELATION", reason: "empresa_mismatch" };
  }
  if (
    correlation.paymentId !== event.paymentId ||
    correlation.externalChargeId !== event.paymentId
  ) {
    return { state: "NO_CANONICAL_CORRELATION", reason: "payment_mismatch" };
  }
  if (correlation.grossAmountCents !== event.grossAmountCents) {
    return { state: "NO_CANONICAL_CORRELATION", reason: "amount_mismatch" };
  }
  return { state: "ELIGIBLE_TO_RECONCILE", reason: "received_and_correlation_exact" };
}
