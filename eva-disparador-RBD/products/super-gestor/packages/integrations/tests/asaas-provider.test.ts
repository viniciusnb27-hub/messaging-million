import { describe, expect, it } from "vitest";
import {
  AsaasProvider,
  AsaasProviderError,
  asaasBaseUrl,
  asaasBasisPointsToPercent,
  asaasCentsToReais,
  asaasReaisToCents,
  mapAsaasPaymentStatus,
  redactAsaasSecrets,
} from "../src/index.js";
import type { CreateChargeInput } from "../src/index.js";

// Valores fictícios: não são credenciais e nunca saem do teste.
const FIXTURE_KEY = "fixture-not-a-real-key-456";
const FIXTURE_WEBHOOK_TOKEN = "fixture-webhook-token-789";
// Texto com o formato de chave Asaas, montado em tempo de execução para não parecer segredo.
const KEY_SHAPED_FIXTURE = ["$", "aact", "_hmlg_", "fixture"].join("");
const ORG = "00000000-0000-4000-8000-000000000001";
const REFERENCE = `flow:${ORG}:00000000-0000-4000-8000-0000000000bb`;

interface Call {
  method: string;
  url: string;
  headers: Record<string, string>;
  body: unknown;
  rawBody: string | null;
}

type Reply = Response | Error;

function urlOf(input: RequestInfo | URL): string {
  if (typeof input === "string") return input;
  return input instanceof URL ? input.href : input.url;
}

function json(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { "content-type": "application/json" },
  });
}

function setup(replies: Reply[], extra: { webhookToken?: string } = {}) {
  const calls: Call[] = [];
  const fetchImpl = (async (input: RequestInfo | URL, init?: RequestInit) => {
    const headers: Record<string, string> = {};
    new Headers(init?.headers).forEach((value, key) => {
      headers[key] = value;
    });
    const rawBody = typeof init?.body === "string" ? init.body : null;
    calls.push({
      method: init?.method ?? "GET",
      url: urlOf(input),
      headers,
      body: rawBody ? (JSON.parse(rawBody) as unknown) : null,
      rawBody,
    });
    const reply = replies.shift();
    if (!reply) throw new Error(`chamada inesperada: ${urlOf(input)}`);
    if (reply instanceof Error) throw reply;
    return reply;
  }) as typeof fetch;
  const provider = new AsaasProvider({
    apiKey: FIXTURE_KEY,
    environment: "SANDBOX",
    fetchImpl,
    ...extra,
  });
  return { provider, calls };
}

function payment(overrides: Record<string, unknown> = {}) {
  return {
    id: "pay_1",
    customer: "cus_1",
    status: "PENDING",
    billingType: "PIX",
    value: 1500.5,
    dueDate: "2026-11-10",
    externalReference: REFERENCE,
    invoiceUrl: "https://sandbox.asaas.com/i/pay_1",
    deleted: false,
    ...overrides,
  };
}

const chargeInput: CreateChargeInput = {
  idempotencyKey: "charge-bb-v1",
  customerId: "00000000-0000-4000-8000-000000000002",
  externalCustomerId: "cus_1",
  amountCents: 150050n,
  method: "PIX",
  dueDate: "2026-11-10",
  description: "Locação semanal",
  allocations: [],
  metadata: {
    externalReference: REFERENCE,
    lateFeeBasisPoints: "200",
    lateInterestMonthlyBasisPoints: "100",
  },
};

describe("conversões do Asaas", () => {
  it("converte centavos e reais sem float", () => {
    expect(asaasCentsToReais(150050n)).toBe(1500.5);
    expect(asaasCentsToReais(1n)).toBe(0.01);
    expect(JSON.stringify({ value: asaasCentsToReais(30n) })).toBe('{"value":0.3}');
    expect(asaasReaisToCents(1500.5)).toBe(150050n);
    expect(asaasReaisToCents("0.29")).toBe(29n);
    expect(() => asaasReaisToCents(1.234)).toThrow(AsaasProviderError);
    expect(() => asaasCentsToReais(0n)).toThrow(AsaasProviderError);
    expect(asaasBasisPointsToPercent(199, "x")).toBe(1.99);
    expect(asaasBasisPointsToPercent(5, "x")).toBe(0.05);
    expect(() => asaasBasisPointsToPercent(1.5, "x")).toThrow(AsaasProviderError);
  });

  it("resolve ambientes e status", () => {
    expect(asaasBaseUrl("SANDBOX")).toBe("https://api-sandbox.asaas.com/v3");
    expect(asaasBaseUrl("PRODUCTION")).toBe("https://api.asaas.com/v3");
    expect(mapAsaasPaymentStatus("OVERDUE")).toBe("PENDING");
    expect(mapAsaasPaymentStatus("RECEIVED")).toBe("PAID");
    expect(mapAsaasPaymentStatus("PENDING", true)).toBe("CANCELLED");
    expect(() => mapAsaasPaymentStatus("NOVO_STATUS")).toThrow(AsaasProviderError);
  });
});

describe("AsaasProvider", () => {
  it("cria cliente quando o CPF não existe e reaproveita quando existe", async () => {
    const { provider, calls } = setup([
      json({ data: [] }),
      json({ id: "cus_new" }),
      json({ data: [{ id: "cus_new" }] }),
    ]);
    const input = {
      idempotencyKey: "customer-1",
      internalCustomerId: "00000000-0000-4000-8000-000000000002",
      name: "João Motorista",
      cpfToken: "123.456.789-09", // gitleaks:allow
      phone: "(11) 98888-7777",
      metadata: { externalReference: `flow:${ORG}:customer-1` },
    };
    await expect(provider.createCustomer(input)).resolves.toEqual({
      externalId: "cus_new",
      status: "ACTIVE",
    });
    await expect(provider.createCustomer(input)).resolves.toEqual({
      externalId: "cus_new",
      status: "ACTIVE",
    });
    expect(calls.map((call) => call.method)).toEqual(["GET", "POST", "GET"]);
    expect(calls[0].url).toBe("https://api-sandbox.asaas.com/v3/customers?cpfCnpj=12345678909");
    expect(calls[1].body).toEqual({
      name: "João Motorista",
      cpfCnpj: "12345678909",
      externalReference: `flow:${ORG}:customer-1`,
      notificationDisabled: true,
      mobilePhone: "11988887777",
    });
    expect(calls[1].headers.access_token).toBe(FIXTURE_KEY);
    expect(calls[1].headers["user-agent"]).toMatch(/^EVA-Flow/);
  });

  it("usa resolveTaxId para destokenizar o CPF", async () => {
    const calls: string[] = [];
    const provider = new AsaasProvider({
      apiKey: FIXTURE_KEY,
      environment: "SANDBOX",
      resolveTaxId: async (token) => (token === "tok_1" ? "11222333000181" : "x"),
      fetchImpl: async (input: RequestInfo | URL) => {
        calls.push(urlOf(input));
        return json({ data: [{ id: "cus_9" }] });
      },
    });
    await provider.createCustomer({
      idempotencyKey: "c",
      internalCustomerId: "00000000-0000-4000-8000-000000000003",
      name: "Celomar Veículos",
      cpfToken: "tok_1",
      metadata: {},
    });
    expect(calls[0]).toContain("cpfCnpj=11222333000181");
  });

  it("cria cobrança PIX com multa e juros nativos e devolve o copia e cola", async () => {
    const { provider, calls } = setup([
      json({ data: [] }),
      json(payment()),
      json({ encodedImage: "iVBOR", payload: "00020101PIX", expirationDate: "2026-11-10" }),
    ]);
    const charge = await provider.createCharge(chargeInput);
    expect(calls.map((call) => `${call.method} ${call.url}`)).toEqual([
      `GET https://api-sandbox.asaas.com/v3/payments?externalReference=${encodeURIComponent(REFERENCE)}`,
      "POST https://api-sandbox.asaas.com/v3/payments",
      "GET https://api-sandbox.asaas.com/v3/payments/pay_1/pixQrCode",
    ]);
    expect(calls[1].body).toEqual({
      customer: "cus_1",
      billingType: "PIX",
      value: 1500.5,
      dueDate: "2026-11-10",
      description: "Locação semanal",
      externalReference: REFERENCE,
      fine: { value: 2, type: "PERCENTAGE" },
      interest: { value: 1 },
    });
    expect(calls[1].rawBody).toContain('"value":1500.5');
    expect(charge).toMatchObject({
      externalId: "pay_1",
      status: "PENDING",
      amountCents: 150050n,
      method: "PIX",
      paymentUrl: "https://sandbox.asaas.com/i/pay_1",
      pixCopyPaste: "00020101PIX",
    });
    expect(JSON.stringify(charge.raw)).not.toContain(FIXTURE_KEY);
  });

  it("envia desconto e devolve linha digitável no boleto", async () => {
    const { provider, calls } = setup([
      json({ data: [] }),
      json(payment({ billingType: "BOLETO" })),
      json({ identificationField: "23790.00000 1", barCode: "2379000" }),
    ]);
    const charge = await provider.createCharge({
      ...chargeInput,
      method: "BOLETO",
      metadata: {
        externalReference: REFERENCE,
        earlyPaymentDiscountBasisPoints: "500",
        discountDueDateLimitDays: "5",
      },
    });
    expect((calls[1].body as Record<string, unknown>).discount).toEqual({
      value: 5,
      dueDateLimitDays: 5,
      type: "PERCENTAGE",
    });
    expect(calls[1].body).not.toHaveProperty("fine");
    expect(charge.boletoBarcode).toBe("23790.00000 1");
    expect(charge.raw.barCode).toBe("2379000");
  });

  it("reaproveita cobrança existente pela externalReference sem criar outra", async () => {
    const { provider, calls } = setup([
      json({ data: [payment({ id: "pay_old", deleted: true }), payment({ id: "pay_live" })] }),
      json({ encodedImage: "iVBOR", payload: "PIX2", expirationDate: "2026-11-10" }),
    ]);
    const charge = await provider.createCharge(chargeInput);
    expect(charge.externalId).toBe("pay_live");
    expect(calls.some((call) => call.method === "POST")).toBe(false);
  });

  it("recusa referência existente com valor diferente", async () => {
    const { provider } = setup([json({ data: [payment({ value: 10 })] })]);
    await expect(provider.createCharge(chargeInput)).rejects.toMatchObject({
      code: "asaas_reference_conflict",
    });
  });

  it("agrupa chamadas concorrentes com a mesma chave", async () => {
    const { provider, calls } = setup([
      json({ data: [] }),
      json(payment()),
      json({ encodedImage: "i", payload: "PIX", expirationDate: "2026-11-10" }),
    ]);
    const [a, b] = await Promise.all([
      provider.createCharge(chargeInput),
      provider.createCharge(chargeInput),
    ]);
    expect(a.externalId).toBe(b.externalId);
    expect(calls).toHaveLength(3);
  });

  it("valida entrada antes de chamar o Asaas", async () => {
    const { provider, calls } = setup([]);
    await expect(
      provider.createCharge({ ...chargeInput, externalCustomerId: undefined }),
    ).rejects.toMatchObject({ code: "asaas_invalid_input" });
    await expect(provider.createCharge({ ...chargeInput, amountCents: -1n })).rejects.toMatchObject(
      { code: "asaas_invalid_input" },
    );
    await expect(
      provider.createCharge({
        ...chargeInput,
        metadata: { ...chargeInput.metadata, lateFeeBasisPoints: "2.5" },
      }),
    ).rejects.toMatchObject({ code: "asaas_invalid_input" });
    await expect(
      provider.createCharge({
        ...chargeInput,
        allocations: [
          { recipientCode: "CELOMAR", productCode: "FUNERAL", amountCents: 1n, ruleVersion: 1 },
        ],
      }),
    ).rejects.toMatchObject({ code: "asaas_invalid_input" });
    await expect(provider.getCharge("../myAccount")).rejects.toMatchObject({
      code: "asaas_invalid_input",
    });
    expect(calls).toHaveLength(0);
  });

  it("cancela cobrança pendente e recusa cancelar paga", async () => {
    const pending = setup([json(payment()), json({ deleted: true, id: "pay_1" })]);
    await expect(pending.provider.cancelCharge("pay_1", "cancel-1")).resolves.toMatchObject({
      status: "CANCELLED",
    });
    expect(pending.calls[1].method).toBe("DELETE");

    const paid = setup([json(payment({ status: "RECEIVED" }))]);
    await expect(paid.provider.cancelCharge("pay_1", "cancel-2")).rejects.toMatchObject({
      code: "asaas_request_rejected",
    });
  });

  it("estorna com valor exato", async () => {
    const { provider, calls } = setup([json(payment({ status: "REFUNDED" }))]);
    await expect(
      provider.refundCharge({
        idempotencyKey: "r1",
        externalChargeId: "pay_1",
        amountCents: 1999n,
        reason: "Devolução do veículo",
      }),
    ).resolves.toMatchObject({ status: "COMPLETED", amountCents: 1999n });
    expect(calls[0].rawBody).toBe('{"value":19.99,"description":"Devolução do veículo"}');
  });

  it("classifica erros 4xx e 5xx sem vazar a chave", async () => {
    const cases: Array<[number, string, boolean]> = [
      [400, "asaas_request_rejected", false],
      [401, "asaas_unauthorized", false],
      [404, "asaas_not_found", false],
      [429, "asaas_rate_limited", true],
      [500, "asaas_unavailable", true],
      [502, "asaas_unavailable", true],
    ];
    for (const [status, code, retryable] of cases) {
      const { provider } = setup([
        json(
          {
            errors: [
              { code: "invalid", description: `chave ${FIXTURE_KEY} ${KEY_SHAPED_FIXTURE}` },
            ],
          },
          status,
        ),
      ]);
      const error = await provider.getCharge("pay_1").catch((caught: unknown) => caught);
      expect(error).toBeInstanceOf(AsaasProviderError);
      const typed = error as AsaasProviderError;
      expect(typed.code).toBe(code);
      expect(typed.retryable).toBe(retryable);
      expect(typed.httpStatus).toBe(status);
      const everything = `${typed.message} ${typed.stack ?? ""} ${JSON.stringify(typed.providerErrors)}`;
      expect(everything).not.toContain(FIXTURE_KEY);
      expect(everything).not.toContain("aact_");
    }
  });

  it("falha de rede e timeout viram erros repetíveis", async () => {
    const network = setup([new TypeError(`connect failed ${FIXTURE_KEY}`)]);
    const error = await network.provider.getCharge("pay_1").catch((caught: unknown) => caught);
    expect(error).toMatchObject({ code: "asaas_unavailable", retryable: true });
    expect((error as Error).message).not.toContain(FIXTURE_KEY);

    const timeout = setup([new DOMException("timeout", "TimeoutError")]);
    await expect(timeout.provider.getCharge("pay_1")).rejects.toMatchObject({
      code: "asaas_timeout",
    });
  });

  it("não expõe a chave ao serializar", () => {
    const { provider } = setup([]);
    expect(JSON.stringify(provider)).toBe('{"provider":"asaas","environment":"SANDBOX"}');
    expect(redactAsaasSecrets(`x ${FIXTURE_KEY} ${KEY_SHAPED_FIXTURE}`, [FIXTURE_KEY])).toBe(
      "x [redacted] [redacted]",
    );
  });

  it("não implementa recebedores nem repasses", async () => {
    const { provider } = setup([]);
    await expect(
      provider.createRecipient({
        idempotencyKey: "r",
        recipientCode: "X",
        legalName: "X",
        taxIdToken: "t",
        metadata: {},
      }),
    ).rejects.toMatchObject({ code: "asaas_unsupported" });
    await expect(provider.getSettlements({ from: "a", to: "b" })).rejects.toMatchObject({
      code: "asaas_unsupported",
    });
  });

  describe("verifyWebhook", () => {
    const body = (event: string, extra: Record<string, unknown> = {}) =>
      new TextEncoder().encode(
        JSON.stringify({
          id: "evt_1",
          event,
          dateCreated: "2026-11-10 10:00:00",
          payment: payment({ status: "RECEIVED", value: 1500.5 }),
          ...extra,
        }),
      );

    it("aceita token correto e mapeia o evento", async () => {
      const { provider } = setup([], { webhookToken: FIXTURE_WEBHOOK_TOKEN });
      const event = await provider.verifyWebhook({
        headers: { "asaas-access-token": FIXTURE_WEBHOOK_TOKEN },
        rawBody: body("PAYMENT_RECEIVED"),
      });
      expect(event).toMatchObject({
        eventId: "evt_1",
        eventType: "PAYMENT_SETTLED",
        occurredAt: "2026-11-10T13:00:00.000Z",
        externalChargeId: "pay_1",
        externalCustomerId: "cus_1",
        amountCents: 150050n,
      });
    });

    it("recusa token ausente, errado ou sem configuração", async () => {
      const configured = setup([], { webhookToken: FIXTURE_WEBHOOK_TOKEN }).provider;
      await expect(
        configured.verifyWebhook({ headers: {}, rawBody: body("PAYMENT_RECEIVED") }),
      ).rejects.toMatchObject({ code: "asaas_webhook_unauthorized" });
      await expect(
        configured.verifyWebhook({
          headers: { "asaas-access-token": "outro" },
          rawBody: body("PAYMENT_RECEIVED"),
        }),
      ).rejects.toMatchObject({ code: "asaas_webhook_unauthorized" });
      const unconfigured = setup([]).provider;
      await expect(
        unconfigured.verifyWebhook({
          headers: { "asaas-access-token": FIXTURE_WEBHOOK_TOKEN },
          rawBody: body("PAYMENT_RECEIVED"),
        }),
      ).rejects.toMatchObject({ code: "asaas_webhook_unauthorized" });
    });

    it("recusa evento desconhecido", async () => {
      const { provider } = setup([], { webhookToken: FIXTURE_WEBHOOK_TOKEN });
      await expect(
        provider.verifyWebhook({
          headers: { "asaas-access-token": FIXTURE_WEBHOOK_TOKEN },
          rawBody: body("ACCOUNT_STATUS_UPDATED"),
        }),
      ).rejects.toMatchObject({ code: "asaas_invalid_response" });
    });
  });
});
