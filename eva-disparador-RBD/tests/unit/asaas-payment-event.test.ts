import { describe, expect, it } from "vitest";
import { normalizeAsaasPaymentEvent } from "../../supabase/functions/_shared/asaas-payment-event.ts";

// Synthetic fixture shaped like an Asaas payment webhook. No provider requests,
// real accounts or authorization decisions are exercised by these parser tests.
const fixture = (event = "PAYMENT_CONFIRMED", status = "CONFIRMED") => ({
  id: "evt_synthetic_001",
  event,
  payment: {
    id: "pay_synthetic_001",
    status,
    value: 100.5,
    netValue: 98.51,
    externalReference: "eva-synthetic-intent-001",
    paymentDate: "2026-09-04",
    customer: "cus_not_for_dto",
    description: "PRIVATE_DESCRIPTION_SENTINEL",
    creditCard: { creditCardToken: "PRIVATE_CARD_SENTINEL" },
  },
});

describe("Asaas payment event normalization (pure parser, not integration)", () => {
  it.each([
    [0, 0],
    [0.29, 29],
    ["100.50", 10050],
    ["90071992547409.91", Number.MAX_SAFE_INTEGER],
  ])("converts canonical decimal %s exactly", (value, expected) => {
    const input = fixture();
    expect(
      normalizeAsaasPaymentEvent({ ...input, payment: { ...input.payment, value } })
        .grossAmountCents,
    ).toBe(expected);
  });

  it("normalizes absent optional fields without inventing financial evidence", () => {
    const input = fixture("PAYMENT_CREATED", "PENDING");
    const payment = { id: input.payment.id, status: "PENDING", value: 10 };
    expect(normalizeAsaasPaymentEvent({ ...input, payment })).toMatchObject({
      category: "OBSERVE",
      netAmountCents: null,
      paymentDate: null,
      externalReference: null,
    });
  });

  it.each(["2026-02-30", "0000-01-01", "2026-9-4", "PRIVATE_DATE_SENTINEL"])(
    "rejects invalid payment dates %#",
    (paymentDate) => {
      const input = fixture();
      expect(() =>
        normalizeAsaasPaymentEvent({ ...input, payment: { ...input.payment, paymentDate } }),
      ).toThrow("invalid_asaas_payment_event");
    },
  );

  it("keeps CONFIRMED and RECEIVED statuses aligned with their event types", () => {
    expect(() => normalizeAsaasPaymentEvent(fixture("PAYMENT_CONFIRMED", "RECEIVED"))).toThrow();
    expect(() => normalizeAsaasPaymentEvent(fixture("PAYMENT_RECEIVED", "CONFIRMED"))).toThrow();
  });

  it.each([
    ["PAYMENT_CONFIRMED", "CONFIRMED", "CONFIRMED"],
    ["PAYMENT_RECEIVED", "RECEIVED", "RECEIVED"],
  ])("keeps %s distinct from settlement", (event, status, category) => {
    expect(normalizeAsaasPaymentEvent(fixture(event, status))).toEqual({
      eventId: "evt_synthetic_001",
      eventType: event,
      paymentId: "pay_synthetic_001",
      paymentStatus: status,
      grossAmountCents: 10050,
      netAmountCents: 9851,
      externalReference: "eva-synthetic-intent-001",
      paymentDate: "2026-09-04",
      category,
    });
  });

  it.each([
    ["PAYMENT_REFUNDED", "REFUNDED"],
    ["PAYMENT_PARTIALLY_REFUNDED", "RECEIVED"],
    ["PAYMENT_REFUND_IN_PROGRESS", "REFUND_IN_PROGRESS"],
    ["PAYMENT_CHARGEBACK_REQUESTED", "CHARGEBACK_REQUESTED"],
    ["PAYMENT_CHARGEBACK_DISPUTE", "CHARGEBACK_DISPUTE"],
  ])("routes %s to review, never automatic money movement", (event, status) => {
    expect(normalizeAsaasPaymentEvent(fixture(event, status)).category).toBe("REVIEW_REQUIRED");
  });

  it.each([
    null,
    undefined,
    [],
    "PRIVATE_INPUT_SENTINEL",
    {},
    { id: "evt", event: "PAYMENT_RECEIVED" },
  ])("rejects invalid envelopes %# without reflecting raw input", (input) => {
    expect(() => normalizeAsaasPaymentEvent(input)).toThrow();
    try {
      normalizeAsaasPaymentEvent(input);
    } catch (error) {
      expect(String(error)).not.toContain("PRIVATE_INPUT_SENTINEL");
    }
  });

  it.each(["", null, 123, "has spaces", "x".repeat(1000)])(
    "rejects malformed payment identifiers %#",
    (id) => {
      const input = fixture();
      expect(() =>
        normalizeAsaasPaymentEvent({ ...input, payment: { ...input.payment, id } }),
      ).toThrow();
    },
  );

  it.each(["", null, 123, {}, "PRIVATE_STATUS_SENTINEL"])(
    "rejects invalid payment status %#",
    (status) => {
      const input = fixture();
      expect(() =>
        normalizeAsaasPaymentEvent({ ...input, payment: { ...input.payment, status } }),
      ).toThrow();
    },
  );

  it.each([
    NaN,
    Infinity,
    -1,
    1.001,
    "1e2",
    "1.001",
    "-1.00",
    Number.MAX_SAFE_INTEGER,
    90071992547409.91,
    {},
    null,
  ])("rejects invalid gross money %#", (value) => {
    const input = fixture();
    expect(() =>
      normalizeAsaasPaymentEvent({ ...input, payment: { ...input.payment, value } }),
    ).toThrow();
  });

  it.each([NaN, Infinity, -1, 1.001, "1e2", Number.MAX_SAFE_INTEGER])(
    "rejects invalid optional net money %#",
    (netValue) => {
      const input = fixture();
      expect(() =>
        normalizeAsaasPaymentEvent({ ...input, payment: { ...input.payment, netValue } }),
      ).toThrow();
    },
  );

  it("never carries raw customer, card or description fields into the DTO", () => {
    const dto = normalizeAsaasPaymentEvent(fixture());
    const encoded = JSON.stringify(dto);
    for (const sentinel of ["PRIVATE_DESCRIPTION_SENTINEL", "PRIVATE_CARD_SENTINEL"])
      expect(encoded).not.toContain(sentinel);
    expect(dto).not.toHaveProperty("payment");
    expect(dto).not.toHaveProperty("customer");
    expect(dto).not.toHaveProperty("customerId");
  });

  it("adds monthly correlation fields only when a subscription id is present", () => {
    const input = fixture("PAYMENT_CREATED", "PENDING");
    const event = normalizeAsaasPaymentEvent({
      ...input,
      payment: {
        ...input.payment,
        subscription: "sub_synthetic_001",
        dueDate: "2026-10-07",
      },
    });
    expect(event).toMatchObject({
      subscriptionId: "sub_synthetic_001",
      customerId: "cus_not_for_dto",
      dueDate: "2026-10-07",
    });
    const legacy = normalizeAsaasPaymentEvent({
      ...input,
      payment: { id: "pay_legacy", status: "PENDING", value: 10 },
    });
    expect(legacy).not.toHaveProperty("subscriptionId");
    expect(legacy).not.toHaveProperty("customerId");
    expect(legacy).not.toHaveProperty("dueDate");
    const oldAvulso = normalizeAsaasPaymentEvent({
      ...input,
      payment: {
        ...input.payment,
        customer: "cus_historical",
        dueDate: "not-a-date",
        invoiceUrl: "http://historical-url-that-was-never-normalized.invalid/",
      },
    });
    expect(oldAvulso).not.toHaveProperty("customerId");
    expect(oldAvulso).not.toHaveProperty("dueDate");
    expect(oldAvulso).not.toHaveProperty("paymentUrl");
  });

  it("maps an optional trusted invoiceUrl to paymentUrl and omits it when absent", () => {
    const input = fixture("PAYMENT_RECEIVED", "RECEIVED");
    const withUrl = normalizeAsaasPaymentEvent({
      ...input,
      payment: {
        ...input.payment,
        subscription: "sub_synthetic_001",
        invoiceUrl: "https://www.asaas.com/i/pay_synthetic_001?source=webhook",
      },
    });
    expect(withUrl.paymentUrl).toBe("https://www.asaas.com/i/pay_synthetic_001?source=webhook");
    const withoutUrl = normalizeAsaasPaymentEvent({
      ...input,
      payment: { ...input.payment, subscription: "sub_synthetic_001", invoiceUrl: undefined },
    });
    expect(withoutUrl).not.toHaveProperty("paymentUrl");
    const explicitNull = normalizeAsaasPaymentEvent({
      ...input,
      payment: { ...input.payment, subscription: "sub_synthetic_001", invoiceUrl: null },
    });
    expect(explicitNull).not.toHaveProperty("paymentUrl");
  });

  it.each([
    "http://www.asaas.com/i/pay_synthetic_001",
    "https://evil.invalid/i/pay_synthetic_001",
    "https://user:secret@www.asaas.com/i/pay_synthetic_001",
    "https://www.asaas.com:8443/i/pay_synthetic_001",
    "https://www.asaas.com/i/pay_synthetic_001#unsafe",
    " https://www.asaas.com/i/pay_synthetic_001",
    "https://www.asaas.com/i/with\nnewline",
    42,
  ])("rejects unsafe or malformed invoiceUrl %#", (invoiceUrl) => {
    const input = fixture("PAYMENT_RECEIVED", "RECEIVED");
    expect(() =>
      normalizeAsaasPaymentEvent({
        ...input,
        payment: { ...input.payment, subscription: "sub_synthetic_monthly", invoiceUrl },
      }),
    ).toThrow("invalid_asaas_payment_event");
  });
});
