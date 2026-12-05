import { afterAll, beforeAll, beforeEach, describe, expect, it, vi } from "vitest";
import { z } from "zod";
import { classifyAsaasInboxEvent } from "../../supabase/functions/_shared/asaas-inbox-processor.ts";
import type { CanonicalAsaasPaymentCorrelation } from "../../supabase/functions/_shared/asaas-inbox-processor.ts";
import type { NormalizedAsaasPaymentEvent } from "../../supabase/functions/_shared/asaas-payment-event.ts";

const state = vi.hoisted(() => ({
  handler: null as null | ((request: Request) => Promise<Response>),
  issue: vi.fn(),
  reconcile: vi.fn(),
  rpc: vi.fn(),
}));

vi.mock("../../supabase/functions/_shared/asaas-webhook-auth.ts", () => ({
  resolveSingleProductionAsaasConnection: () => ({ accountRef: "asaas-production" }),
}));
vi.mock("../../supabase/functions/_shared/finance-sale-checkout.ts", () => ({
  issueAsaasSaleCheckout: state.issue,
  reconcileAsaasSaleCheckout: state.reconcile,
  isAsaasCheckoutExternalEffectPossible: () => true,
}));
vi.mock("../../supabase/functions/_shared/finance-sale-checkout-command.ts", () => ({
  isCheckoutEffectsEnabled: () => true,
}));
vi.mock("../../supabase/functions/_shared/request-security.ts", () => ({
  z,
  HttpError: class extends Error {
    constructor(
      readonly status: number,
      readonly code: string,
      message: string,
    ) {
      super(message);
    }
  },
  handlePreflight: () => null,
  requirePost: () => undefined,
  requireUser: async () => ({ id: "11111111-1111-4111-8111-111111111111" }),
  readValidatedJson: async (request: Request, schema: z.ZodType) =>
    schema.parse(await request.json()),
  createServiceClient: () => ({
    // Conta padrão (MobiMedical): o checkout confere antes da chave; aqui a empresa é a dona.
    rpc: (...args: [string, Record<string, unknown>?]) =>
      args[0] === "eva_billing_default_account_allowed"
        ? Promise.resolve({ data: { allowed: true }, error: null })
        : state.rpc(...args),
  }),
  jsonResponse: (_: Request, status: number, body: unknown) => Response.json(body, { status }),
  errorResponse: (_: Request, error: { status?: number; code?: string }) =>
    Response.json({ error: error.code }, { status: error.status ?? 500 }),
}));

const empresaId = "33333333-3333-4333-8333-333333333333";
const contractId = "44444444-4444-4444-8444-444444444444";
const installmentId = "55555555-5555-4555-8555-555555555555";
const intentId = "22222222-2222-4222-8222-222222222222";
const receipt = {
  customerId: "customer_fixture",
  paymentId: "payment_fixture",
  checkoutUrl: "https://www.asaas.com/i/payment_fixture",
  amountCents: 3990,
  currency: "BRL",
  externalReference: "checkout_fixture",
};

const checkoutContext = (status?: string) => ({
  intentId,
  status,
  externalReference: receipt.externalReference,
  amountCents: receipt.amountCents,
  dueDate: "2026-09-22",
  currency: "BRL",
  customer: { legalName: "Paciente Sintético", document: "12345678901", phone: "11999999999" },
});

const issueRequest = () =>
  new Request("https://eva.invalid/checkout", {
    method: "POST",
    body: JSON.stringify({
      action: "issue",
      empresa_id: empresaId,
      contract_id: contractId,
      installment_id: installmentId,
      idempotency_key: "mobimedical-closure-fixture",
      acknowledge_external_effect: true,
      reason: "synthetic closure test",
    }),
  });

beforeAll(async () => {
  vi.stubGlobal("Deno", {
    serve: (handler: typeof state.handler) => {
      state.handler = handler;
    },
    env: { toObject: () => ({}) },
  });
  await import("../../supabase/functions/eva-finance-sale-checkout/index.ts");
});

afterAll(() => vi.unstubAllGlobals());

beforeEach(() => {
  vi.clearAllMocks();
  state.issue.mockResolvedValue(receipt);
  state.reconcile.mockResolvedValue(receipt);
  state.rpc.mockImplementation(async (name: string) => {
    if (name === "eva_finance_accepted_sale_checkout_authorization_context")
      return { data: { productCode: "MOBIMEDICAL" }, error: null };
    if (name === "eva_finance_accepted_sale_checkout_claim")
      return { data: { outcome: "claimed", intentId }, error: null };
    if (name === "eva_finance_asaas_runtime_secret")
      return { data: "synthetic-token", error: null };
    if (name === "eva_finance_accepted_sale_checkout_context")
      return { data: checkoutContext(), error: null };
    if (name === "eva_finance_accepted_sale_checkout_finish")
      return { data: { intentId, status: "CREATED" }, error: null };
    return { data: null, error: null };
  });
});

describe("MobiMedical financial closure", () => {
  it("reuses a completed idempotent checkout without a new Asaas POST", async () => {
    state.rpc.mockImplementation(async (name: string) => {
      if (name === "eva_finance_accepted_sale_checkout_authorization_context")
        return { data: { productCode: "MOBIMEDICAL" }, error: null };
      if (name === "eva_finance_accepted_sale_checkout_claim")
        return { data: { outcome: "created", intentId }, error: null };
      return { data: null, error: null };
    });

    const response = await state.handler!(issueRequest());

    expect(response.status).toBe(200);
    expect(await response.json()).toMatchObject({ externalEffects: true, replayed: true });
    expect(state.issue).not.toHaveBeenCalled();
    expect(state.reconcile).not.toHaveBeenCalled();
  });

  it("turns an uncertain provider dispatch into UNKNOWN and never retries the POST", async () => {
    state.issue.mockRejectedValue(new TypeError("synthetic connection reset after dispatch"));

    const response = await state.handler!(issueRequest());

    expect(response.status).toBe(202);
    expect(await response.json()).toMatchObject({
      data: { intentId, status: "UNKNOWN", externalEffects: true },
      reconciled: false,
    });
    expect(state.issue).toHaveBeenCalledTimes(1);
    expect(state.rpc).toHaveBeenCalledWith(
      "eva_finance_accepted_sale_checkout_unknown",
      expect.objectContaining({ p_intent_id: intentId }),
    );
    expect(
      state.rpc.mock.calls.some(
        ([name]) => name === "eva_finance_accepted_sale_checkout_failed_before_dispatch",
      ),
    ).toBe(false);
  });

  it("reconciles UNKNOWN with a read-only provider lookup, never issuing another charge", async () => {
    state.rpc.mockImplementation(async (name: string) => {
      if (name === "eva_finance_accepted_sale_checkout_context")
        return { data: checkoutContext("UNKNOWN"), error: null };
      if (name === "eva_finance_asaas_runtime_secret")
        return { data: "synthetic-token", error: null };
      if (name === "eva_finance_accepted_sale_checkout_finish")
        return { data: { intentId, status: "CREATED" }, error: null };
      return { data: null, error: null };
    });
    const request = new Request("https://eva.invalid/checkout", {
      method: "POST",
      body: JSON.stringify({
        action: "reconcile",
        empresa_id: empresaId,
        intent_id: intentId,
        reason: "synthetic reconciliation test",
      }),
    });

    const response = await state.handler!(request);

    expect(response.status).toBe(200);
    expect(await response.json()).toMatchObject({ externalEffects: false, reconciled: true });
    expect(state.reconcile).toHaveBeenCalledTimes(1);
    expect(state.issue).not.toHaveBeenCalled();
  });

  it("keeps divergent, refund, and out-of-order webhooks from granting the benefit", () => {
    const correlation: CanonicalAsaasPaymentCorrelation = {
      empresaId,
      paymentId: receipt.paymentId,
      externalChargeId: receipt.paymentId,
      grossAmountCents: receipt.amountCents,
      productKey: "MOBIMEDICAL",
    };
    const paymentReceived: NormalizedAsaasPaymentEvent = {
      eventId: "evt_received",
      eventType: "PAYMENT_RECEIVED",
      paymentId: receipt.paymentId,
      paymentStatus: "RECEIVED",
      grossAmountCents: receipt.amountCents,
      netAmountCents: null,
      externalReference: receipt.externalReference,
      paymentDate: "2026-09-22",
      category: "RECEIVED",
    };
    const classify = (event: NormalizedAsaasPaymentEvent, current = correlation) =>
      classifyAsaasInboxEvent({ empresaId, event, correlation: current });

    expect(classify({ ...paymentReceived, grossAmountCents: 1 })).toEqual({
      state: "NO_CANONICAL_CORRELATION",
      reason: "amount_mismatch",
    });
    expect(
      classify({
        ...paymentReceived,
        eventId: "evt_refund",
        eventType: "PAYMENT_REFUNDED",
        paymentStatus: "REFUNDED",
        category: "REVIEW_REQUIRED",
      }),
    ).toEqual({ state: "HOLD", reason: "review_required" });
    expect(
      classify({
        ...paymentReceived,
        eventId: "evt_confirmed_first",
        eventType: "PAYMENT_CONFIRMED",
        paymentStatus: "CONFIRMED",
        category: "CONFIRMED",
      }),
    ).toEqual({ state: "OBSERVED", reason: "confirmed_not_eligible" });
    expect(classify(paymentReceived)).toEqual({
      state: "ELIGIBLE_TO_RECONCILE",
      reason: "received_and_correlation_exact",
    });
  });
});
