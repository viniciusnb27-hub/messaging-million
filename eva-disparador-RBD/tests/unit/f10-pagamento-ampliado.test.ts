import { describe, expect, it, vi } from "vitest";
import {
  issueAsaasPatientSubscription,
  reconcileAsaasPatientSubscription,
} from "../../supabase/functions/_shared/finance-patient-subscription.ts";
import {
  issueAsaasRefund,
  readAsaasRefundState,
} from "../../supabase/functions/_shared/finance-refund.ts";
import {
  canDecideRefund,
  canExecuteRefund,
  readRefundBoard,
  refundableCents,
} from "../../src/lib/eva/finance/refunds";
import {
  formatCnpj,
  ownerKindLabel,
  readCnpjMoneySummary,
} from "../../src/lib/eva/finance/cnpj-money";
import { readPatientPaymentOptions } from "../../src/lib/patient-payment-options";

vi.mock("@/integrations/supabase/client", () => ({ supabase: {} }));
vi.mock("@/hooks/usePatientAuth", () => ({ usePatientCompatibleAuth: () => ({ user: null }) }));
vi.mock("@/lib/patient-auth-client", () => ({ patientDataRequest: vi.fn() }));

const input = {
  token: "synthetic-token",
  externalReference: "eva_patient_plan:contract-1:cycle-1",
  amountCents: 4990,
  dueDate: "2026-10-21",
  customer: { legalName: "Pessoa Sintética", document: "52998224725", phone: "11999999999" },
};
const response = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), { status, headers: { "content-type": "application/json" } });
const subscription = (billingType: string) => ({
  id: "sub_synthetic_1",
  customer: "cus_synthetic_1",
  status: "ACTIVE",
  billingType,
  cycle: "MONTHLY",
  value: 49.9,
  nextDueDate: input.dueDate,
  externalReference: input.externalReference,
});
const payment = (billingType: string) => ({
  id: "pay_synthetic_1",
  subscription: "sub_synthetic_1",
  customer: "cus_synthetic_1",
  billingType,
  value: 49.9,
  dueDate: input.dueDate,
  status: "PENDING",
  externalReference: input.externalReference,
  invoiceUrl: "https://www.asaas.com/i/synthetic",
});

function fakeAsaas(billingType: string, calls: { url: string; method: string; body?: unknown }[]) {
  return async (url: string | URL | Request, init?: RequestInit) => {
    const path = String(url);
    const method = init?.method ?? "GET";
    calls.push({
      url: path,
      method,
      body: typeof init?.body === "string" ? JSON.parse(init.body) : undefined,
    });
    if (path.includes("/subscriptions?")) return response({ data: [], hasMore: false });
    if (path.includes("/customers?"))
      return response({
        data: [{ id: "cus_synthetic_1", cpfCnpj: input.customer.document }],
        hasMore: false,
      });
    if (method === "POST" && path.endsWith("/subscriptions"))
      return response(subscription(billingType));
    if (path.includes("/subscriptions/sub_synthetic_1/payments?"))
      return response({ data: [payment(billingType)], hasMore: false });
    throw new Error("unexpected synthetic request");
  };
}

describe("F10 cartão recorrente pela fatura do Asaas", () => {
  it("sem forma de pagamento continua PIX, igual a hoje", async () => {
    const calls: { url: string; method: string; body?: unknown }[] = [];
    const receipt = await issueAsaasPatientSubscription(input, fakeAsaas("PIX", calls));
    expect(receipt.status).toBe("CREATED");
    expect(calls.find((call) => call.method === "POST")?.body).toMatchObject({
      billingType: "PIX",
    });
  });

  it("cartão cria a assinatura CREDIT_CARD sem nenhum dado de cartão", async () => {
    const calls: { url: string; method: string; body?: unknown }[] = [];
    const receipt = await issueAsaasPatientSubscription(
      { ...input, billingType: "CREDIT_CARD" },
      fakeAsaas("CREDIT_CARD", calls),
    );
    expect(receipt.status).toBe("CREATED");
    const post = calls.filter((call) => call.method === "POST");
    expect(post).toHaveLength(1);
    const body = post[0].body as Record<string, unknown>;
    expect(body.billingType).toBe("CREDIT_CARD");
    for (const key of ["creditCard", "creditCardHolderInfo", "creditCardToken", "remoteIp"])
      expect(body).not.toHaveProperty(key);
    if (receipt.status === "CREATED")
      expect(receipt.payment.invoiceUrl).toBe("https://www.asaas.com/i/synthetic");
  });

  it("recusa assinatura com forma diferente da pedida (nunca troca PIX por cartão)", async () => {
    const calls: { url: string; method: string; body?: unknown }[] = [];
    await expect(
      issueAsaasPatientSubscription(input, fakeAsaas("CREDIT_CARD", calls)),
    ).rejects.toMatchObject({ code: "subscription_mismatch", externalEffectPossible: true });
  });

  it("reconcilia o cartão só por GET e recusa forma inválida", async () => {
    const calls: { url: string; method: string }[] = [];
    const receipt = await reconcileAsaasPatientSubscription(
      { ...input, billingType: "CREDIT_CARD", subscriptionId: "sub_synthetic_1" },
      async (url, init) => {
        const path = String(url);
        calls.push({ url: path, method: init?.method ?? "GET" });
        if (path.endsWith("/subscriptions/sub_synthetic_1"))
          return response(subscription("CREDIT_CARD"));
        if (path.endsWith("/customers/cus_synthetic_1"))
          return response({ id: "cus_synthetic_1", cpfCnpj: input.customer.document });
        if (path.includes("/payments?"))
          return response({ data: [payment("CREDIT_CARD")], hasMore: false });
        throw new Error("unexpected");
      },
    );
    expect(receipt?.status).toBe("CREATED");
    expect(calls.every((call) => call.method === "GET")).toBe(true);
    await expect(
      reconcileAsaasPatientSubscription({ ...input, billingType: "BOLETO" as never }, async () =>
        response({}),
      ),
    ).rejects.toMatchObject({ code: "invalid_input" });
  });

  it("opções do portal: qualquer coisa estranha vira o fluxo de hoje", () => {
    expect(readPatientPaymentOptions(null)).toEqual({ cardEnabled: false, singleScreen: false });
    expect(readPatientPaymentOptions({ cardEnabled: "true", singleScreen: 1 })).toEqual({
      cardEnabled: false,
      singleScreen: false,
    });
    expect(readPatientPaymentOptions({ cardEnabled: true, singleScreen: true })).toEqual({
      cardEnabled: true,
      singleScreen: true,
    });
  });
});

describe("F10 estorno no Asaas", () => {
  it("estorno total não manda valor; parcial manda em reais; um POST só", async () => {
    const bodies: unknown[] = [];
    const fetcher = async (_url: string | URL | Request, init?: RequestInit) => {
      bodies.push(JSON.parse(String(init?.body)));
      return response({ id: "pay_1", status: "REFUNDED" });
    };
    expect(
      await issueAsaasRefund(
        { token: "t", paymentId: "pay_1", amountCents: 5990, fullRefund: true, description: "x" },
        fetcher,
      ),
    ).toEqual({ outcome: "REFUNDED", providerStatus: "REFUNDED", errorCode: null });
    await issueAsaasRefund(
      { token: "t", paymentId: "pay_1", amountCents: 1050, fullRefund: false, description: "x" },
      fetcher,
    );
    expect(bodies[0]).not.toHaveProperty("value");
    expect(bodies[1]).toMatchObject({ value: 10.5 });
  });

  it("recusa do Asaas = nada feito; rede ou 5xx = em conferência", async () => {
    const refused = await issueAsaasRefund(
      { token: "t", paymentId: "pay_1", amountCents: 100, fullRefund: true, description: "x" },
      async () => response({ errors: [{ description: "segredo do provedor" }] }, 400),
    );
    expect(refused).toEqual({
      outcome: "FAILED",
      providerStatus: null,
      errorCode: "refund_rejected",
    });
    const lost = await issueAsaasRefund(
      { token: "t", paymentId: "pay_1", amountCents: 100, fullRefund: true, description: "x" },
      async () => {
        throw new Error("network");
      },
    );
    expect(lost.outcome).toBe("UNKNOWN");
    const down = await issueAsaasRefund(
      { token: "t", paymentId: "pay_1", amountCents: 100, fullRefund: true, description: "x" },
      async () => response({}, 503),
    );
    expect(down.outcome).toBe("UNKNOWN");
  });

  it("id inválido não chama o Asaas", async () => {
    const fetcher = vi.fn();
    const result = await issueAsaasRefund(
      { token: "t", paymentId: "../x", amountCents: 100, fullRefund: true, description: "x" },
      fetcher,
    );
    expect(result.outcome).toBe("FAILED");
    expect(fetcher).not.toHaveBeenCalled();
  });

  it("conferência é só GET e prova pelo status do pagamento", async () => {
    const methods: string[] = [];
    const result = await readAsaasRefundState(
      { token: "t", paymentId: "pay_1", fullRefund: true },
      async (_url, init) => {
        methods.push(init?.method ?? "GET");
        return response({ id: "pay_1", status: "REFUND_REQUESTED" });
      },
    );
    expect(result.outcome).toBe("REFUNDED");
    expect(methods).toEqual(["GET"]);
    const partial = await readAsaasRefundState(
      { token: "t", paymentId: "pay_1", fullRefund: false },
      async () => response({ id: "pay_1", status: "RECEIVED" }),
    );
    expect(partial).toMatchObject({ outcome: "UNKNOWN", errorCode: "refund_partial_needs_review" });
  });

  it("parcial: 2xx do POST é o aceite; conferência acha o estorno pelo valor (só GET)", async () => {
    const accepted = await issueAsaasRefund(
      { token: "t", paymentId: "pay_1", amountCents: 1050, fullRefund: false, description: "x" },
      async () => response({ id: "pay_1", status: "RECEIVED" }),
    );
    expect(accepted.outcome).toBe("REFUNDED");
    const methods: string[] = [];
    const found = await readAsaasRefundState(
      { token: "t", paymentId: "pay_1", fullRefund: false, amountCents: 1050 },
      async (url, init) => {
        methods.push(init?.method ?? "GET");
        return String(url).endsWith("/refunds")
          ? response({
              data: [
                { value: 10.5, status: "DONE" },
                { value: 3, status: "CANCELLED" },
              ],
            })
          : response({ id: "pay_1", status: "RECEIVED" });
      },
    );
    expect(found.outcome).toBe("REFUNDED");
    expect(methods).toEqual(["GET", "GET"]);
    const other = await readAsaasRefundState(
      { token: "t", paymentId: "pay_1", fullRefund: false, amountCents: 300 },
      async (url) =>
        String(url).endsWith("/refunds")
          ? response({ data: [{ value: 3, status: "CANCELLED" }] })
          : response({ id: "pay_1", status: "RECEIVED" }),
    );
    expect(other.outcome).toBe("UNKNOWN");
  });
});

describe("F10 telas: estorno e dinheiro por CNPJ", () => {
  it("lê o quadro de estornos de forma defensiva", () => {
    expect(readRefundBoard(null)).toEqual({
      enabled: false,
      canRequest: false,
      canDecide: false,
      items: [],
      refundable: [],
    });
    const board = readRefundBoard({
      enabled: true,
      canRequest: true,
      canDecide: true,
      items: [
        { id: "a", status: "REQUESTED", requestedAt: "2026-10-29", requestedByMe: true },
        { id: "b", status: "REQUESTED", requestedAt: "2026-10-29", requestedByMe: false },
        { id: "c", status: "APPROVED", requestedAt: "2026-10-29" },
        { id: "d", status: "HACKED", requestedAt: "2026-10-29" },
      ],
      refundable: [
        { paymentId: "p", paidAt: "2026-10-29", amountCents: 5990, refundedCents: 1000 },
      ],
    });
    expect(board.items.map((item) => item.id)).toEqual(["a", "b", "c"]);
    expect(canDecideRefund(board, board.items[0])).toBe(false);
    expect(canDecideRefund(board, board.items[1])).toBe(true);
    expect(canExecuteRefund(board, board.items[2])).toBe(true);
    expect(refundableCents(board.refundable[0])).toBe(4990);
  });

  it("separa dinheiro próprio de dinheiro de cliente", () => {
    const summary = readCnpjMoneySummary({
      enabled: true,
      periodMonth: "2026-10-01",
      rows: [
        {
          empresaId: "e1",
          empresaName: "MobiMedical",
          ownerKind: "platform",
          legacyAccount: true,
          legalDocument: "67043320000108",
          revenueCents: 100,
          receivedCents: 50,
          openCents: 50,
        },
        { empresaId: "e2", ownerKind: "customer", legalDocument: "123", revenueCents: 10 },
      ],
      totals: { own: { revenueCents: 100 }, customer: { revenueCents: 10 } },
    });
    expect(summary.enabled).toBe(true);
    expect(summary.own.revenueCents).toBe(100);
    expect(summary.customer.revenueCents).toBe(10);
    expect(formatCnpj(summary.rows[0].legalDocument)).toBe("67.043.320/0001-08");
    expect(formatCnpj(summary.rows[1].legalDocument)).toBe("CNPJ não cadastrado");
    expect(ownerKindLabel(summary.rows[0])).toBe("Dinheiro próprio (conta padrão da MobiMedical)");
    expect(ownerKindLabel(summary.rows[1])).toBe("Dinheiro de cliente");
    expect(readCnpjMoneySummary(undefined).enabled).toBe(false);
  });
});
