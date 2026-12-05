import {
  AsaasClient,
  AsaasError,
  asaasBaseUrl,
  basisPointsToPercent,
  centsToReais,
  reaisToCents,
  redactAsaasSecrets,
} from "./asaas-client.ts";

// Valor fictício: não é uma chave Asaas e nunca é enviado para fora do teste.
const FIXTURE_KEY = "fixture-not-a-real-key-123";
// Texto com o formato de chave Asaas, montado em tempo de execução para não parecer segredo.
const KEY_SHAPED_FIXTURE = ["$", "aact", "_hmlg_", "fixture"].join("");
const ORG = "00000000-0000-4000-8000-000000000001";
const INSTALLMENT = "00000000-0000-4000-8000-0000000000aa";
const REFERENCE = `flow:${ORG}:${INSTALLMENT}`;

function assert(condition: unknown, message: string): asserts condition {
  if (!condition) throw new Error(message);
}

function assertEquals(actual: unknown, expected: unknown, label = "valor") {
  const a = JSON.stringify(actual, (_k, v: unknown) => (typeof v === "bigint" ? `${v}n` : v));
  const e = JSON.stringify(expected, (_k, v: unknown) => (typeof v === "bigint" ? `${v}n` : v));
  if (a !== e) throw new Error(`${label}: esperado ${e}, recebido ${a}.`);
}

async function assertRejects(
  run: () => Promise<unknown>,
  check: (error: AsaasError) => void,
): Promise<void> {
  try {
    await run();
  } catch (error) {
    assert(error instanceof AsaasError, `erro inesperado: ${String(error)}`);
    check(error);
    return;
  }
  throw new Error("esperava rejeição");
}

interface Call {
  method: string;
  url: string;
  headers: Record<string, string>;
  body: unknown;
  rawBody: string | null;
}

type Reply = Response | Error | (() => Response | Promise<Response>);

function json(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { "content-type": "application/json" },
  });
}

function fakeFetch(replies: Reply[]) {
  const calls: Call[] = [];
  const impl = (async (input: RequestInfo | URL, init?: RequestInit) => {
    const headers: Record<string, string> = {};
    new Headers(init?.headers).forEach((value, key) => {
      headers[key] = value;
    });
    const rawBody = typeof init?.body === "string" ? init.body : null;
    calls.push({
      method: init?.method ?? "GET",
      url: String(input),
      headers,
      body: rawBody ? (JSON.parse(rawBody) as unknown) : null,
      rawBody,
    });
    const reply = replies.shift();
    if (!reply) throw new Error(`chamada inesperada: ${String(input)}`);
    if (reply instanceof Error) throw reply;
    return typeof reply === "function" ? reply() : reply;
  }) as typeof fetch;
  return { impl, calls };
}

function client(replies: Reply[], environment: "SANDBOX" | "PRODUCTION" = "SANDBOX") {
  const fake = fakeFetch(replies);
  return {
    asaas: new AsaasClient({ apiKey: FIXTURE_KEY, environment }, fake.impl),
    calls: fake.calls,
  };
}

function paymentJson(overrides: Record<string, unknown> = {}) {
  return {
    object: "payment",
    id: "pay_123",
    customer: "cus_123",
    status: "PENDING",
    billingType: "PIX",
    value: 1234.56,
    netValue: 1233.57,
    dueDate: "2026-11-10",
    description: "Parcela 1/12",
    externalReference: REFERENCE,
    invoiceUrl: "https://sandbox.asaas.com/i/pay_123",
    deleted: false,
    ...overrides,
  };
}

const paymentInput = {
  customer: "cus_123",
  billingType: "PIX" as const,
  valueCents: 123456n,
  dueDate: "2026-11-10",
  description: "Parcela 1/12",
  externalReference: REFERENCE,
  idempotencyKey: "installment-aa-v1",
};

Deno.test("resolve a URL base por ambiente", () => {
  assertEquals(asaasBaseUrl("SANDBOX"), "https://api-sandbox.asaas.com/v3");
  assertEquals(asaasBaseUrl("PRODUCTION"), "https://api.asaas.com/v3");
});

Deno.test("converte centavos e reais de forma exata", () => {
  assertEquals(centsToReais(123456n), 1234.56);
  assertEquals(centsToReais(1n), 0.01);
  assertEquals(centsToReais(10n), 0.1);
  assertEquals(centsToReais(100n), 1);
  assertEquals(centsToReais(999_999_999_999_999n), 9999999999999.99);
  assertEquals(JSON.stringify({ value: centsToReais(1999n) }), '{"value":19.99}');
  // 0.1 + 0.2 em float daria 0.30000000000000004; aqui não há soma em float.
  assertEquals(JSON.stringify({ value: centsToReais(30n) }), '{"value":0.3}');
  assertEquals(reaisToCents(1234.56), 123456n);
  assertEquals(reaisToCents(0.29), 29n);
  assertEquals(reaisToCents(1.005e2), 10050n);
  assertEquals(reaisToCents("10.5"), 1050n);
  assertEquals(reaisToCents(-3.1), -310n);
  for (const bad of [0n, -1n, 1_000_000_000_000_000n]) {
    let threw = false;
    try {
      centsToReais(bad);
    } catch (error) {
      threw = error instanceof AsaasError && error.code === "asaas_invalid_input";
    }
    assert(threw, `deveria rejeitar ${bad}`);
  }
  let threw = false;
  try {
    reaisToCents(1.234);
  } catch (error) {
    threw = error instanceof AsaasError && error.code === "asaas_invalid_response";
  }
  assert(threw, "deveria rejeitar mais de 2 casas decimais");
});

Deno.test("converte basis points em percentual exato", () => {
  assertEquals(basisPointsToPercent(200, "Multa"), 2);
  assertEquals(basisPointsToPercent(199, "Multa"), 1.99);
  assertEquals(basisPointsToPercent(5, "Multa"), 0.05);
  assertEquals(basisPointsToPercent(10_000, "Multa"), 100);
});

Deno.test("cria cliente quando não há cadastro com o CPF", async () => {
  const { asaas, calls } = client([json({ data: [] }), json({ id: "cus_new" })]);
  const result = await asaas.findOrCreateCustomer({
    name: "Maria Motorista",
    cpfCnpj: "123.456.789-09",
    email: "maria@example.com",
    mobilePhone: "(11) 99999-0000",
    externalReference: `flow:${ORG}:customer-1`,
  });
  assertEquals(result, { id: "cus_new" });
  assertEquals(calls.length, 2);
  assertEquals(calls[0]!.method, "GET");
  assertEquals(calls[0]!.url, "https://api-sandbox.asaas.com/v3/customers?cpfCnpj=12345678909");
  assertEquals(calls[1]!.method, "POST");
  assertEquals(calls[1]!.url, "https://api-sandbox.asaas.com/v3/customers");
  assertEquals(calls[1]!.body, {
    name: "Maria Motorista",
    cpfCnpj: "12345678909",
    externalReference: `flow:${ORG}:customer-1`,
    notificationDisabled: true,
    email: "maria@example.com",
    mobilePhone: "11999990000",
  });
  assertEquals(calls[1]!.headers["access_token"], FIXTURE_KEY);
  assertEquals(calls[1]!.headers["content-type"], "application/json");
  assert(calls[1]!.headers["user-agent"]?.startsWith("EVA-Flow"), "user-agent ausente");
});

Deno.test("reaproveita cliente existente pelo CPF/CNPJ", async () => {
  const { asaas, calls } = client(
    [
      json({
        data: [
          { id: "cus_old", deleted: true },
          { id: "cus_ok", deleted: false },
        ],
      }),
    ],
    "PRODUCTION",
  );
  const result = await asaas.findOrCreateCustomer({
    name: "Celomar Veículos",
    cpfCnpj: "11.222.333/0001-81",
    externalReference: `flow:${ORG}:customer-2`,
  });
  assertEquals(result, { id: "cus_ok" });
  assertEquals(calls.length, 1);
  assertEquals(calls[0]!.url, "https://api.asaas.com/v3/customers?cpfCnpj=11222333000181");
});

Deno.test(
  "H19: cliente existente com aviso do Asaas ligado é desligado só quando pedido",
  async () => {
    const { asaas, calls } = client([
      json({ data: [{ id: "cus_fam", deleted: false, notificationDisabled: false }] }),
      json({ id: "cus_fam", notificationDisabled: true }),
    ]);
    const result = await asaas.findOrCreateCustomer({
      name: "Titular Família",
      cpfCnpj: "123.456.789-09",
      externalReference: `flow-person:${ORG}:person-1`,
      ensureNotificationDisabled: true,
    });
    assertEquals(result, { id: "cus_fam" });
    assertEquals(calls.length, 2);
    assertEquals(calls[1]!.method, "POST");
    assertEquals(calls[1]!.url, "https://api-sandbox.asaas.com/v3/customers/cus_fam");
    assertEquals(calls[1]!.body, { notificationDisabled: true });

    // Já desligado: nada é alterado.
    const quiet = client([json({ data: [{ id: "cus_q", notificationDisabled: true }] })]);
    await quiet.asaas.findOrCreateCustomer({
      name: "Titular Família",
      cpfCnpj: "12345678909",
      externalReference: `flow-person:${ORG}:person-2`,
      ensureNotificationDisabled: true,
    });
    assertEquals(quiet.calls.length, 1);

    // Sem pedir (Celomar): cliente existente não é alterado.
    const legacy = client([json({ data: [{ id: "cus_v", notificationDisabled: false }] })]);
    await legacy.asaas.findOrCreateCustomer({
      name: "Cliente Veículo",
      cpfCnpj: "12345678909",
      externalReference: `flow-customer:${ORG}:cp-1`,
    });
    assertEquals(legacy.calls.length, 1);

    // Cliente novo da família nasce com avisos do Asaas desligados.
    const fresh = client([json({ data: [] }), json({ id: "cus_new_fam" })]);
    await fresh.asaas.findOrCreateCustomer({
      name: "Titular Família",
      cpfCnpj: "12345678909",
      externalReference: `flow-person:${ORG}:person-3`,
      ensureNotificationDisabled: true,
    });
    const body = fresh.calls[1]!.body as Record<string, unknown>;
    assertEquals(body.notificationDisabled, true);
    assert(!("ensureNotificationDisabled" in body), "opção interna não vai para o Asaas");
  },
);

Deno.test("cria cobrança com valor em reais, multa, juros e desconto", async () => {
  const { asaas, calls } = client([json({ data: [] }), json(paymentJson())]);
  const payment = await asaas.createPayment({
    ...paymentInput,
    fineBasisPoints: 200,
    interestMonthlyBasisPoints: 100,
    discountBasisPoints: 250,
    discountDueDateLimitDays: 3,
  });
  assertEquals(calls.length, 2);
  assertEquals(
    calls[0]!.url,
    `https://api-sandbox.asaas.com/v3/payments?externalReference=${encodeURIComponent(REFERENCE)}`,
  );
  assertEquals(calls[1]!.method, "POST");
  assertEquals(calls[1]!.body, {
    customer: "cus_123",
    billingType: "PIX",
    value: 1234.56,
    dueDate: "2026-11-10",
    description: "Parcela 1/12",
    externalReference: REFERENCE,
    fine: { value: 2, type: "PERCENTAGE" },
    interest: { value: 1 },
    discount: { value: 2.5, dueDateLimitDays: 3, type: "PERCENTAGE" },
  });
  assert(calls[1]!.rawBody?.includes('"value":1234.56'), "valor serializado errado");
  assertEquals(payment.id, "pay_123");
  assertEquals(payment.valueCents, 123456n);
  assertEquals(payment.netValueCents, 123357n);
  assertEquals(payment.externalReference, REFERENCE);
});

Deno.test("omite multa, juros e desconto quando são zero ou ausentes", async () => {
  const { asaas, calls } = client([json({ data: [] }), json(paymentJson())]);
  await asaas.createPayment({
    ...paymentInput,
    fineBasisPoints: 0,
    interestMonthlyBasisPoints: 0,
  });
  const body = calls[1]!.body as Record<string, unknown>;
  assert(!("fine" in body), "fine não deveria ir");
  assert(!("interest" in body), "interest não deveria ir");
  assert(!("discount" in body), "discount não deveria ir");
});

Deno.test("juros fracionados vão com duas casas exatas", async () => {
  const { asaas, calls } = client([json({ data: [] }), json(paymentJson())]);
  await asaas.createPayment({
    ...paymentInput,
    fineBasisPoints: 199,
    interestMonthlyBasisPoints: 33,
  });
  assert(calls[1]!.rawBody?.includes('"fine":{"value":1.99,"type":"PERCENTAGE"}'), "multa errada");
  assert(calls[1]!.rawBody?.includes('"interest":{"value":0.33}'), "juros errados");
});

Deno.test("reaproveita cobrança existente pela externalReference", async () => {
  const { asaas, calls } = client([
    json({
      data: [
        paymentJson({ id: "pay_removed", deleted: true }),
        paymentJson({ id: "pay_other", externalReference: "flow:outra:ref" }),
        paymentJson({ id: "pay_existing" }),
      ],
    }),
  ]);
  const payment = await asaas.createPayment(paymentInput);
  assertEquals(payment.id, "pay_existing");
  assertEquals(calls.length, 1);
  assertEquals(calls[0]!.method, "GET");
});

Deno.test("recusa reaproveitar cobrança com mesma referência e valor diferente", async () => {
  const { asaas, calls } = client([json({ data: [paymentJson({ value: 99.9 })] })]);
  await assertRejects(
    () => asaas.createPayment(paymentInput),
    (error) => {
      assertEquals(error.code, "asaas_reference_conflict");
      assertEquals(error.retryable, false);
    },
  );
  assertEquals(calls.length, 1);
});

Deno.test("chamadas concorrentes com a mesma chave criam uma só cobrança", async () => {
  const { asaas, calls } = client([json({ data: [] }), json(paymentJson())]);
  const [first, second] = await Promise.all([
    asaas.createPayment(paymentInput),
    asaas.createPayment(paymentInput),
  ]);
  assertEquals(first.id, second.id);
  assertEquals(calls.length, 2);
});

Deno.test("valida entrada antes de chamar o Asaas", async () => {
  const { asaas, calls } = client([]);
  await assertRejects(
    () => asaas.createPayment({ ...paymentInput, valueCents: 0n }),
    (error) => assertEquals(error.code, "asaas_invalid_input"),
  );
  await assertRejects(
    () => asaas.createPayment({ ...paymentInput, dueDate: "2026-02-30" }),
    (error) => assertEquals(error.code, "asaas_invalid_input"),
  );
  await assertRejects(
    () => asaas.createPayment({ ...paymentInput, fineBasisPoints: 1.5 }),
    (error) => assertEquals(error.code, "asaas_invalid_input"),
  );
  await assertRejects(
    () => asaas.createPayment({ ...paymentInput, idempotencyKey: " " }),
    (error) => assertEquals(error.code, "asaas_invalid_input"),
  );
  await assertRejects(
    () => asaas.getPayment("../myAccount"),
    (error) => assertEquals(error.code, "asaas_invalid_input"),
  );
  await assertRejects(
    () => asaas.findOrCreateCustomer({ name: "X", cpfCnpj: "123", externalReference: "flow:x" }),
    (error) => assertEquals(error.code, "asaas_invalid_input"),
  );
  assertEquals(calls.length, 0);
});

Deno.test("lê cobrança, PIX, boleto e cancela", async () => {
  const { asaas, calls } = client([
    json(paymentJson({ status: "RECEIVED", paymentDate: "2026-11-09" })),
    json({
      encodedImage: "iVBORw0KGgo=",
      payload: "00020101PIX",
      expirationDate: "2026-11-10 23:59:59",
    }),
    json({ identificationField: "23790.00000 1", nossoNumero: "1", barCode: "23790000" }),
    json({ deleted: true, id: "pay_123" }),
  ]);
  const payment = await asaas.getPayment("pay_123");
  assertEquals(payment.status, "RECEIVED");
  assertEquals(payment.paymentDate, "2026-11-09");
  const pix = await asaas.getPixQrCode("pay_123");
  assertEquals(pix.payload, "00020101PIX");
  const boleto = await asaas.getBoletoIdentificationField("pay_123");
  assertEquals(boleto, { identificationField: "23790.00000 1", barCode: "23790000" });
  await asaas.cancelPayment("pay_123");
  assertEquals(
    calls.map(
      (call) => `${call.method} ${call.url.replace("https://api-sandbox.asaas.com/v3", "")}`,
    ),
    [
      "GET /payments/pay_123",
      "GET /payments/pay_123/pixQrCode",
      "GET /payments/pay_123/identificationField",
      "DELETE /payments/pay_123",
    ],
  );
});

Deno.test("erro 4xx não é repetível e traz os erros do Asaas sem a chave", async () => {
  const { asaas } = client([
    json(
      {
        errors: [
          {
            code: "invalid_value",
            description: `Valor inválido para a chave ${FIXTURE_KEY} e ${KEY_SHAPED_FIXTURE}`,
          },
        ],
      },
      400,
    ),
  ]);
  await assertRejects(
    () => asaas.getPayment("pay_123"),
    (error) => {
      assertEquals(error.code, "asaas_request_rejected");
      assertEquals(error.httpStatus, 400);
      assertEquals(error.retryable, false);
      assertEquals(error.providerErrors[0]!.code, "invalid_value");
      const everything = `${error.message} ${error.stack ?? ""} ${JSON.stringify(error.providerErrors)}`;
      assert(!everything.includes(FIXTURE_KEY), "a chave vazou no erro");
      assert(!everything.includes("aact_"), "padrão de chave vazou no erro");
    },
  );
});

Deno.test("classifica 401, 404, 429 e 5xx", async () => {
  const cases: Array<[number, string, boolean]> = [
    [401, "asaas_unauthorized", false],
    [403, "asaas_unauthorized", false],
    [404, "asaas_not_found", false],
    [422, "asaas_request_rejected", false],
    [429, "asaas_rate_limited", true],
    [500, "asaas_unavailable", true],
    [503, "asaas_unavailable", true],
  ];
  for (const [status, code, retryable] of cases) {
    const { asaas } = client([new Response("<html>erro</html>", { status })]);
    await assertRejects(
      () => asaas.getPayment("pay_123"),
      (error) => {
        assertEquals(error.code, code, `código para ${status}`);
        assertEquals(error.retryable, retryable, `retryable para ${status}`);
        assertEquals(error.httpStatus, status);
        assert(!error.message.includes(FIXTURE_KEY), "a chave vazou");
      },
    );
  }
});

Deno.test("falha de rede, timeout e resposta inválida viram erros seguros", async () => {
  const network = client([new TypeError(`falha ao conectar com ${FIXTURE_KEY}`)]);
  await assertRejects(
    () => network.asaas.getPayment("pay_123"),
    (error) => {
      assertEquals(error.code, "asaas_unavailable");
      assertEquals(error.retryable, true);
      assert(!error.message.includes(FIXTURE_KEY), "a chave vazou");
    },
  );
  const timeout = client([new DOMException("tempo esgotado", "TimeoutError")]);
  await assertRejects(
    () => timeout.asaas.getPayment("pay_123"),
    (error) => assertEquals(error.code, "asaas_timeout"),
  );
  const invalid = client([new Response("não é json", { status: 200 })]);
  await assertRejects(
    () => invalid.asaas.getPayment("pay_123"),
    (error) => assertEquals(error.code, "asaas_invalid_response"),
  );
  const malformed = client([json({ id: "pay_123" })]);
  await assertRejects(
    () => malformed.asaas.getPayment("pay_123"),
    (error) => assertEquals(error.code, "asaas_invalid_response"),
  );
});

Deno.test("o cliente serializado não expõe a chave", () => {
  const { asaas } = client([]);
  const serialized = JSON.stringify({ asaas });
  assert(!serialized.includes(FIXTURE_KEY), "a chave vazou na serialização");
  assertEquals(serialized, '{"asaas":{"provider":"asaas","environment":"SANDBOX"}}');
  assertEquals(
    redactAsaasSecrets(`a ${FIXTURE_KEY} b ${KEY_SHAPED_FIXTURE}`, [FIXTURE_KEY]),
    "a [redacted] b [redacted]",
  );
});
