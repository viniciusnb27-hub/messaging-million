import { describe, expect, it } from "vitest";
import {
  classifyAsaasInboxEvent,
  type CanonicalAsaasPaymentCorrelation,
} from "../../supabase/functions/_shared/asaas-inbox-processor.ts";
import type { NormalizedAsaasPaymentEvent } from "../../supabase/functions/_shared/asaas-payment-event.ts";

const empresaId = "11111111-1111-4111-8111-111111111111";
const correlation: CanonicalAsaasPaymentCorrelation = {
  empresaId,
  paymentId: "pay_fixture",
  externalChargeId: "pay_fixture",
  grossAmountCents: 1001,
  productKey: "MOBIMEDICAL",
};
const received: NormalizedAsaasPaymentEvent = {
  eventId: "evt_received",
  eventType: "PAYMENT_RECEIVED",
  paymentId: "pay_fixture",
  paymentStatus: "RECEIVED",
  grossAmountCents: 1001,
  netAmountCents: null,
  externalReference: null,
  paymentDate: "2026-09-05",
  category: "RECEIVED",
};

const classify = (
  event = received,
  currentCorrelation: CanonicalAsaasPaymentCorrelation | null | undefined = correlation,
  currentEmpresaId = empresaId,
) =>
  classifyAsaasInboxEvent({ empresaId: currentEmpresaId, event, correlation: currentCorrelation });

describe("Asaas inbox pre-command classifier", () => {
  it("makes only exact PAYMENT_RECEIVED correlation eligible to reconcile", () => {
    expect(classify()).toEqual({
      state: "ELIGIBLE_TO_RECONCILE",
      reason: "received_and_correlation_exact",
    });
  });

  it("never makes PAYMENT_CONFIRMED eligible", () => {
    expect(
      classify({
        ...received,
        eventId: "evt_confirmed",
        eventType: "PAYMENT_CONFIRMED",
        paymentStatus: "CONFIRMED",
        category: "CONFIRMED",
      }),
    ).toEqual({ state: "OBSERVED", reason: "confirmed_not_eligible" });
  });

  it("holds refund and chargeback categories for a later compensating command", () => {
    expect(
      classify({
        ...received,
        eventId: "evt_review",
        eventType: "PAYMENT_REFUNDED",
        paymentStatus: "REFUNDED",
        category: "REVIEW_REQUIRED",
      }),
    ).toEqual({ state: "HOLD", reason: "review_required" });
  });

  it.each([
    ["missing", null, empresaId, "missing_or_invalid"],
    ["invalid product", { ...correlation, productKey: "" }, empresaId, "missing_or_invalid"],
    [
      "empresa",
      { ...correlation, empresaId: "22222222-2222-4222-8222-222222222222" },
      empresaId,
      "empresa_mismatch",
    ],
    [
      "payment",
      { ...correlation, externalChargeId: "other_charge" },
      empresaId,
      "payment_mismatch",
    ],
    ["amount", { ...correlation, grossAmountCents: 1000 }, empresaId, "amount_mismatch"],
  ] as const)(
    "refuses %s correlation without posting",
    (_case, currentCorrelation, currentEmpresaId, reason) => {
      expect(classify(received, currentCorrelation, currentEmpresaId)).toEqual({
        state: "NO_CANONICAL_CORRELATION",
        reason,
      });
    },
  );

  it("observes unrelated categories without interpreting them as payment", () => {
    expect(
      classify({
        ...received,
        eventId: "evt_observe",
        eventType: "PAYMENT_OVERDUE",
        paymentStatus: "OVERDUE",
        category: "OBSERVE",
      }),
    ).toEqual({ state: "OBSERVED", reason: "event_not_payment_received" });
  });
});
