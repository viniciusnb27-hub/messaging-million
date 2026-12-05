import {
  authenticateAsaasWebhook,
  classifyAsaasEvent,
  constantTimeTokenEquals,
  createAsaasWebhookHandler,
  mapAsaasEventType,
  mapAsaasPaymentStatus,
  parseAsaasCents,
  parseAsaasWebhookPayload,
  parseFlowExternalReference,
  reconcileWithAsaasPayment,
  supabaseAsaasWebhookDependencies,
  type AsaasPaymentLookup,
  type AsaasPaymentReader,
  type AsaasPaymentSnapshot,
  type AsaasWebhookCredentials,
  type AsaasWebhookDependencies,
  type NormalizedFlowAsaasEvent,
  type OrganizationTokenVerification,
} from "./asaas-webhook.ts";

// Valores fictícios só para teste; nenhum é credencial real.
const ORG = "0b8f2f6e-5c7a-4c1e-9d3a-2f1e0a9b8c7d";
const INSTALLMENT = "6a1d9c3e-8b2f-4e7a-a1c5-3d9e7f0b2a4c";
const ORG_TOKEN = "teste-token-organizacao";
const ENV_TOKEN = "teste-token-ambiente";

function assertEquals(actual: unknown, expected: unknown, message = "") {
  const left = JSON.stringify(actual);
  const right = JSON.stringify(expected);
  if (left !== right) throw new Error(`${message} esperado ${right}, recebido ${left}`);
}

function assertThrows(fn: () => unknown, message: string) {
  try {
    fn();
  } catch (error) {
    if (error instanceof TypeError) return;
    throw error;
  }
  throw new Error(`${message}: deveria lançar TypeError`);
}

async function json(response: Response): Promise<Record<string, unknown>> {
  return (await response.json()) as Record<string, unknown>;
}

function asaasBody(overrides: Record<string, unknown> = {}, payment: Record<string, unknown> = {}) {
  return {
    id: "evt_05b708f961d739ea7eba7e4db318f621",
    event: "PAYMENT_RECEIVED",
    dateCreated: "2026-10-16 10:00:00",
    payment: {
      object: "payment",
      id: "pay_080225913252",
      customer: "cus_000005219613",
      value: 1250.5,
      netValue: 1248.51,
      originalValue: null,
      billingType: "PIX",
      status: "RECEIVED",
      dueDate: "2026-10-15",
      paymentDate: "2026-10-16",
      externalReference: `flow:${ORG}:${INSTALLMENT}`,
      ...payment,
    },
    ...overrides,
  };
}

function request(body: unknown, token: string | null = ORG_TOKEN, method = "POST") {
  const headers = new Headers({ "content-type": "application/json" });
  if (token !== null) headers.set("asaas-access-token", token);
  return new Request("https://flow.test/functions/v1/asaas-webhook", {
    method,
    headers,
    body: method === "POST" ? (typeof body === "string" ? body : JSON.stringify(body)) : undefined,
  });
}

function dependencies(
  options: {
    organization?:
      OrganizationTokenVerification | ((token: string) => OrganizationTokenVerification);
    fallback?: string;
    duplicate?: boolean;
  } = {},
) {
  const received: NormalizedFlowAsaasEvent[] = [];
  const deps: AsaasWebhookDependencies = {
    async verifyOrganizationToken(_organizationId, token) {
      const organization =
        options.organization ?? ((value: string) => (value === ORG_TOKEN ? "MATCH" : "MISMATCH"));
      return typeof organization === "function" ? organization(token) : organization;
    },
    fallbackToken: () => options.fallback,
    // A API do Asaas confirma o mesmo pagamento de asaasBody() (L21).
    async fetchPayment(_organizationId, paymentId) {
      return {
        found: true,
        payment: {
          id: paymentId,
          status: "RECEIVED",
          billingType: "PIX",
          valueCents: 125050,
          netValueCents: 124851,
          externalReference: `flow:${ORG}:${INSTALLMENT}`,
          dueDate: "2026-10-15",
          paymentDate: "2026-10-16",
          deleted: false,
        },
      };
    },
    async receive(_organizationId, event) {
      received.push(event);
      return { duplicate: options.duplicate ?? false, ignored: false };
    },
  };
  return { deps, received };
}

Deno.test("converte reais em centavos sem ponto flutuante", () => {
  assertEquals(parseAsaasCents(1250.5), 125050);
  assertEquals(parseAsaasCents("0.07"), 7);
  assertEquals(parseAsaasCents(100), 10000);
  assertThrows(() => parseAsaasCents(-1), "negativo");
  assertThrows(() => parseAsaasCents(1.005), "três casas");
  assertThrows(() => parseAsaasCents("1e3"), "notação científica");
  assertThrows(() => parseAsaasCents(Number.NaN), "NaN");
});

Deno.test("lê externalReference flow:<org>:<parcela> e rejeita outros formatos", () => {
  assertEquals(parseFlowExternalReference(`flow:${ORG.toUpperCase()}:${INSTALLMENT}`), {
    organizationId: ORG,
    receivableId: INSTALLMENT,
  });
  assertEquals(parseFlowExternalReference(`eva:${ORG}:${INSTALLMENT}`), null);
  assertEquals(parseFlowExternalReference(`flow:${ORG}`), null);
  assertEquals(parseFlowExternalReference(`flow:${ORG}:${INSTALLMENT}:extra`), null);
  assertEquals(parseFlowExternalReference(null), null);
});

Deno.test("classifica eventos como no modelo da EVA", () => {
  assertEquals(classifyAsaasEvent("PAYMENT_RECEIVED", "RECEIVED"), "PAYMENT");
  assertEquals(classifyAsaasEvent("PAYMENT_RECEIVED", "RECEIVED_IN_CASH"), "PAYMENT");
  assertEquals(classifyAsaasEvent("PAYMENT_CONFIRMED", "CONFIRMED"), "PAYMENT");
  assertEquals(classifyAsaasEvent("PAYMENT_CONFIRMED", "RECEIVED"), "PAYMENT");
  assertEquals(classifyAsaasEvent("PAYMENT_RECEIVED_IN_CASH", "RECEIVED_IN_CASH"), "PAYMENT");
  assertEquals(classifyAsaasEvent("PAYMENT_CONFIRMED", "PENDING"), "REVIEW");
  assertEquals(classifyAsaasEvent("PAYMENT_RECEIVED", "REFUNDED"), "REVIEW");
  assertEquals(classifyAsaasEvent("PAYMENT_REFUNDED", "REFUNDED"), "REVERSAL");
  assertEquals(classifyAsaasEvent("PAYMENT_RECEIVED_IN_CASH_UNDONE", "PENDING"), "REVERSAL");
  assertEquals(classifyAsaasEvent("PAYMENT_PARTIALLY_REFUNDED", "RECEIVED"), "REVIEW");
  assertEquals(
    classifyAsaasEvent("PAYMENT_CHARGEBACK_REQUESTED", "CHARGEBACK_REQUESTED"),
    "CHARGEBACK",
  );
  assertEquals(classifyAsaasEvent("PAYMENT_RESTORED", "PENDING"), "RESTORED");
  assertEquals(classifyAsaasEvent("PAYMENT_OVERDUE", "OVERDUE"), "OVERDUE");
  assertEquals(classifyAsaasEvent("PAYMENT_DELETED", "PENDING"), "CANCELLED");
  assertEquals(classifyAsaasEvent("PAYMENT_CREATED", "PENDING"), "OBSERVE");
});

Deno.test("usa o mesmo mapeamento de status e eventos do AsaasProvider", () => {
  assertEquals(mapAsaasEventType("PAYMENT_CONFIRMED"), "PAYMENT_CONFIRMED");
  assertEquals(mapAsaasEventType("PAYMENT_RECEIVED"), "PAYMENT_SETTLED");
  assertEquals(mapAsaasEventType("PAYMENT_DELETED"), "CHARGE_CANCELLED");
  assertEquals(mapAsaasEventType("PAYMENT_OVERDUE"), "CHARGE_PENDING");
  assertEquals(mapAsaasEventType("PAYMENT_ANTICIPATED"), null);
  assertEquals(mapAsaasPaymentStatus("CONFIRMED"), "PAID");
  assertEquals(mapAsaasPaymentStatus("RECEIVED"), "PAID");
  assertEquals(mapAsaasPaymentStatus("OVERDUE"), "PENDING");
  assertEquals(mapAsaasPaymentStatus("REFUNDED"), "REFUNDED");
  assertEquals(mapAsaasPaymentStatus("toString"), null);
});

Deno.test("normaliza o evento de pagamento do Flow", () => {
  const parsed = parseAsaasWebhookPayload(asaasBody());
  if (parsed.kind !== "FLOW") throw new Error("deveria ser evento do Flow");
  assertEquals(parsed.event, {
    eventId: "evt_05b708f961d739ea7eba7e4db318f621",
    eventType: "PAYMENT_RECEIVED",
    paymentId: "pay_080225913252",
    paymentStatus: "RECEIVED",
    billingType: "PIX",
    valueCents: 125050,
    netValueCents: 124851,
    originalValueCents: null,
    externalReference: `flow:${ORG}:${INSTALLMENT}`,
    organizationId: ORG,
    receivableId: INSTALLMENT,
    paymentDate: "2026-10-16",
    dueDate: "2026-10-15",
    flowEventType: "PAYMENT_SETTLED",
    flowChargeStatus: "PAID",
    category: "PAYMENT",
  });
});

Deno.test("evento sem referência do Flow ou fora de pagamento não é roteado", () => {
  assertEquals(parseAsaasWebhookPayload(asaasBody({}, { externalReference: "outro-sistema" })), {
    kind: "UNROUTED",
    reason: "not_flow",
  });
  assertEquals(
    parseAsaasWebhookPayload(asaasBody({}, { externalReference: null })).kind,
    "UNROUTED",
  );
  assertEquals(
    parseAsaasWebhookPayload({ id: "evt_1", event: "TRANSFER_DONE", transfer: {} }).kind,
    "UNROUTED",
  );
  // Referência de cliente Asaas (flow-customer:) não é cobrança do Flow.
  assertEquals(
    parseAsaasWebhookPayload(
      asaasBody({}, { externalReference: `flow-customer:${ORG}:${INSTALLMENT}` }),
    ),
    { kind: "UNROUTED", reason: "not_flow" },
  );
  assertEquals(parseAsaasWebhookPayload(asaasBody({}, { externalReference: "flow:abc" })), {
    kind: "UNROUTED",
    reason: "invalid_flow_reference",
  });
  // Cobrança de outra origem com dados fora do padrão do Flow também é só descartada.
  assertEquals(
    parseAsaasWebhookPayload({
      id: "",
      event: "x",
      payment: { externalReference: "mobi:1", value: "?" },
    }).kind,
    "UNROUTED",
  );
});

Deno.test("rejeita payload malformado", () => {
  assertThrows(() => parseAsaasWebhookPayload(null), "nulo");
  assertThrows(() => parseAsaasWebhookPayload([]), "array");
  assertThrows(() => parseAsaasWebhookPayload(asaasBody({ id: "" })), "id vazio");
  assertThrows(() => parseAsaasWebhookPayload(asaasBody({ event: "payment received" })), "evento");
  assertThrows(() => parseAsaasWebhookPayload(asaasBody({}, { value: "abc" })), "valor");
  assertThrows(
    () => parseAsaasWebhookPayload(asaasBody({}, { paymentDate: "2026-02-30" })),
    "data",
  );
  assertThrows(() => parseAsaasWebhookPayload(asaasBody({}, { id: "pay 1" })), "id com espaço");
});

Deno.test("comparação de token em tempo constante", async () => {
  assertEquals(await constantTimeTokenEquals(ORG_TOKEN, ORG_TOKEN), true);
  assertEquals(await constantTimeTokenEquals(ORG_TOKEN, `${ORG_TOKEN}x`), false);
  assertEquals(await constantTimeTokenEquals("", ORG_TOKEN), false);
});

Deno.test("autenticação: token da organização tem precedência sobre o fallback", async () => {
  const verify = async (_org: string, token: string): Promise<OrganizationTokenVerification> =>
    token === ORG_TOKEN ? "MATCH" : "MISMATCH";
  const base = { organizationId: ORG, verifyOrganizationToken: verify, fallbackToken: ENV_TOKEN };
  assertEquals(
    await authenticateAsaasWebhook({ ...base, suppliedToken: ORG_TOKEN }),
    "AUTHENTICATED",
  );
  // Organização com token próprio não aceita o token de ambiente.
  assertEquals(
    await authenticateAsaasWebhook({ ...base, suppliedToken: ENV_TOKEN }),
    "UNAUTHENTICATED",
  );
  assertEquals(await authenticateAsaasWebhook({ ...base, suppliedToken: null }), "UNAUTHENTICATED");
});

Deno.test("autenticação: sem token no Vault usa ASAAS_WEBHOOK_TOKEN", async () => {
  const verify = async (): Promise<OrganizationTokenVerification> => "NOT_CONFIGURED";
  const base = { organizationId: ORG, verifyOrganizationToken: verify };
  assertEquals(
    await authenticateAsaasWebhook({ ...base, fallbackToken: ENV_TOKEN, suppliedToken: ENV_TOKEN }),
    "AUTHENTICATED",
  );
  assertEquals(
    await authenticateAsaasWebhook({ ...base, fallbackToken: ENV_TOKEN, suppliedToken: "outro" }),
    "UNAUTHENTICATED",
  );
  assertEquals(
    await authenticateAsaasWebhook({ ...base, fallbackToken: undefined, suppliedToken: ENV_TOKEN }),
    "UNAVAILABLE",
  );
});

Deno.test("handler grava no inbox e responde 200", async () => {
  const { deps, received } = dependencies();
  const response = await createAsaasWebhookHandler(deps)(request(asaasBody()));
  assertEquals(response.status, 200);
  assertEquals(await response.json(), { accepted: true, duplicate: false, ignored: false });
  assertEquals(received.length, 1);
  assertEquals(received[0].organizationId, ORG);
  assertEquals(received[0].receivableId, INSTALLMENT);
});

Deno.test("handler responde 200 em evento duplicado", async () => {
  const { deps } = dependencies({ duplicate: true });
  const response = await createAsaasWebhookHandler(deps)(request(asaasBody()));
  assertEquals(response.status, 200);
  assertEquals((await json(response)).duplicate, true);
});

Deno.test("handler recusa token ausente ou errado sem gravar", async () => {
  const { deps, received } = dependencies();
  const handler = createAsaasWebhookHandler(deps);
  assertEquals((await handler(request(asaasBody(), null))).status, 401);
  const wrong = await handler(request(asaasBody(), "token-errado"));
  assertEquals(wrong.status, 401);
  const text = await wrong.text();
  if (text.includes(ORG_TOKEN) || text.includes("token-errado")) {
    throw new Error("resposta não pode ecoar token");
  }
  assertEquals(received.length, 0);
});

Deno.test("handler descarta referência de organização inexistente sem gravar", async () => {
  const { deps, received } = dependencies({
    organization: "UNKNOWN_ORGANIZATION",
    fallback: ENV_TOKEN,
  });
  const response = await createAsaasWebhookHandler(deps)(request(asaasBody(), ENV_TOKEN));
  assertEquals(response.status, 200);
  assertEquals((await json(response)).ignored, true);
  assertEquals(received.length, 0);
});

Deno.test("handler sem token configurado responde 503", async () => {
  const { deps, received } = dependencies({ organization: "NOT_CONFIGURED" });
  const response = await createAsaasWebhookHandler(deps)(request(asaasBody()));
  assertEquals(response.status, 503);
  assertEquals(received.length, 0);
});

Deno.test("handler responde 200 e descarta evento de outra origem da conta", async () => {
  let verified = 0;
  const { deps, received } = dependencies();
  const verify = deps.verifyOrganizationToken;
  deps.verifyOrganizationToken = async (organizationId, token) => {
    verified += 1;
    return verify(organizationId, token);
  };
  const handler = createAsaasWebhookHandler(deps);
  const logs: string[] = [];
  const originalInfo = console.info;
  console.info = (...args: unknown[]) => logs.push(args.map(String).join(" "));
  try {
    const body = asaasBody(
      {},
      {
        externalReference: "mobimedical:assinatura:42",
        customer: "cus_pessoa_real",
        description: "Plano de Fulano de Tal",
      },
    );
    const ok = await handler(request(body, "token-da-conta-mobimedical"));
    assertEquals(ok.status, 200);
    assertEquals(await ok.json(), { accepted: true, duplicate: false, ignored: true });
  } finally {
    console.info = originalInfo;
  }
  assertEquals(received.length, 0);
  assertEquals(verified, 0);
  const logged = logs.join(" | ");
  for (const forbidden of [
    "cus_pessoa_real",
    "Fulano",
    "pay_080225913252",
    "evt_",
    "mobimedical",
  ]) {
    if (logged.includes(forbidden)) throw new Error(`log não pode conter ${forbidden}`);
  }
});

Deno.test("handler passa a organização da referência para a verificação e o inbox", async () => {
  const seen: string[] = [];
  const { deps } = dependencies();
  deps.verifyOrganizationToken = async (organizationId) => {
    seen.push(organizationId);
    return "MATCH";
  };
  deps.receive = async (organizationId, event) => {
    seen.push(organizationId, event.receivableId);
    return { duplicate: false, ignored: true };
  };
  const response = await createAsaasWebhookHandler(deps)(request(asaasBody()));
  assertEquals(response.status, 200);
  assertEquals((await json(response)).ignored, true);
  assertEquals(seen, [ORG, ORG, INSTALLMENT]);
});

Deno.test("handler valida método, JSON e tamanho", async () => {
  const { deps } = dependencies();
  const handler = createAsaasWebhookHandler(deps);
  assertEquals((await handler(request(null, ORG_TOKEN, "GET"))).status, 405);
  assertEquals((await handler(request(null, ORG_TOKEN, "OPTIONS"))).status, 204);
  assertEquals((await handler(request("{nao-json", ORG_TOKEN))).status, 400);
  const big = JSON.stringify(asaasBody({ padding: "x".repeat(300_000) }));
  assertEquals((await handler(request(big, ORG_TOKEN))).status, 413);
});

Deno.test("handler responde 503 quando o inbox falha", async () => {
  const { deps } = dependencies();
  deps.receive = async () => {
    throw new Error("db down");
  };
  const response = await createAsaasWebhookHandler(deps)(request(asaasBody()));
  assertEquals(response.status, 503);
});

// ---------------------------------------------------------------------------
// L21: token por empresa e conferência do pagamento na API do Asaas.
// ---------------------------------------------------------------------------

function apiPayment(overrides: Partial<AsaasPaymentSnapshot> = {}): AsaasPaymentLookup {
  return {
    found: true,
    payment: {
      id: "pay_080225913252",
      status: "RECEIVED",
      billingType: "PIX",
      valueCents: 125050,
      netValueCents: 124851,
      externalReference: `flow:${ORG}:${INSTALLMENT}`,
      dueDate: "2026-10-15",
      paymentDate: "2026-10-16",
      deleted: false,
      ...overrides,
    },
  };
}

function withApi(lookup: AsaasPaymentLookup | (() => Promise<AsaasPaymentLookup>)) {
  const setup = dependencies();
  const calls: string[] = [];
  setup.deps.fetchPayment = async (organizationId, paymentId) => {
    calls.push(`${organizationId}:${paymentId}`);
    return typeof lookup === "function" ? await lookup() : lookup;
  };
  return { ...setup, calls };
}

Deno.test("L21: empresa com conta própria e sem token não aceita o token geral", async () => {
  const verify = async (): Promise<OrganizationTokenVerification> => "TOKEN_REQUIRED";
  assertEquals(
    await authenticateAsaasWebhook({
      organizationId: ORG,
      verifyOrganizationToken: verify,
      fallbackToken: ENV_TOKEN,
      suppliedToken: ENV_TOKEN,
    }),
    "UNAVAILABLE",
  );
  const { deps, received } = dependencies({ organization: "TOKEN_REQUIRED", fallback: ENV_TOKEN });
  const response = await createAsaasWebhookHandler(deps)(request(asaasBody(), ENV_TOKEN));
  assertEquals(response.status, 503);
  assertEquals(received.length, 0);
});

Deno.test("L21: empresa com token próprio exige esse token, nunca o geral", async () => {
  const { deps, received } = dependencies({ fallback: ENV_TOKEN });
  const handler = createAsaasWebhookHandler(deps);
  assertEquals((await handler(request(asaasBody(), ENV_TOKEN))).status, 401);
  assertEquals((await handler(request(asaasBody(), ORG_TOKEN))).status, 200);
  assertEquals(received.length, 1);
});

Deno.test("L21: o webhook busca o pagamento na API antes de gravar", async () => {
  const { deps, received, calls } = withApi(apiPayment());
  const response = await createAsaasWebhookHandler(deps)(request(asaasBody()));
  assertEquals(response.status, 200);
  assertEquals(calls, [`${ORG}:pay_080225913252`]);
  assertEquals(received.length, 1);
  assertEquals(received[0].category, "PAYMENT");
});

Deno.test("L21: pagamento que a API não mostra como pago fica retido (REVIEW)", async () => {
  const { deps, received } = withApi(apiPayment({ status: "PENDING", paymentDate: null }));
  const response = await createAsaasWebhookHandler(deps)(request(asaasBody()));
  assertEquals(response.status, 200);
  assertEquals(received.length, 1);
  assertEquals(received[0].paymentStatus, "PENDING");
  assertEquals(received[0].category, "REVIEW");
  assertEquals(received[0].flowChargeStatus, "PENDING");
});

Deno.test("L21: valor gravado é o da API, não o do corpo do webhook", async () => {
  const { deps, received } = withApi(apiPayment({ valueCents: 100, netValueCents: 99 }));
  await createAsaasWebhookHandler(deps)(request(asaasBody()));
  assertEquals(received[0].valueCents, 100);
  assertEquals(received[0].netValueCents, 99);
});

Deno.test("L21: pagamento inexistente ou de outra referência não é gravado", async () => {
  for (const lookup of [
    { found: false } as AsaasPaymentLookup,
    apiPayment({ externalReference: `flow:${ORG}:0b8f2f6e-5c7a-4c1e-9d3a-000000000000` }),
    apiPayment({ externalReference: null }),
    apiPayment({ id: "pay_outro" }),
  ]) {
    const { deps, received } = withApi(lookup);
    const response = await createAsaasWebhookHandler(deps)(request(asaasBody()));
    assertEquals(response.status, 200);
    assertEquals((await json(response)).ignored, true);
    assertEquals(received.length, 0);
  }
});

Deno.test("L21: API do Asaas fora do ar responde 503 sem gravar", async () => {
  const { deps, received } = withApi(async () => {
    throw new Error("asaas_payment_check_unavailable");
  });
  const response = await createAsaasWebhookHandler(deps)(request(asaasBody()));
  assertEquals(response.status, 503);
  assertEquals(received.length, 0);
});

Deno.test("L21: estorno, chargeback e exclusão só seguem quando a API confirma", async () => {
  const cases: Array<[string, string, AsaasPaymentLookup, number]> = [
    ["PAYMENT_REFUNDED", "REFUNDED", apiPayment({ status: "RECEIVED" }), 0],
    ["PAYMENT_REFUNDED", "REFUNDED", apiPayment({ status: "REFUNDED" }), 1],
    ["PAYMENT_CHARGEBACK_REQUESTED", "CHARGEBACK_REQUESTED", apiPayment(), 0],
    [
      "PAYMENT_CHARGEBACK_REQUESTED",
      "CHARGEBACK_REQUESTED",
      apiPayment({ status: "CHARGEBACK_REQUESTED" }),
      1,
    ],
    ["PAYMENT_DELETED", "PENDING", apiPayment({ status: "PENDING" }), 0],
    ["PAYMENT_DELETED", "PENDING", apiPayment({ status: "PENDING", deleted: true }), 1],
    ["PAYMENT_DELETED", "PENDING", { found: false }, 1],
  ];
  for (const [event, status, lookup, expected] of cases) {
    const { deps, received } = withApi(lookup);
    const response = await createAsaasWebhookHandler(deps)(
      request(asaasBody({ event }, { status })),
    );
    assertEquals(response.status, 200, `${event}/${status}`);
    assertEquals(received.length, expected, `${event}/${status}`);
  }
});

Deno.test("L21: evento só informativo não chama a API", async () => {
  const { deps, received, calls } = withApi(apiPayment());
  const response = await createAsaasWebhookHandler(deps)(
    request(asaasBody({ event: "PAYMENT_CREATED" }, { status: "PENDING" })),
  );
  assertEquals(response.status, 200);
  assertEquals(calls.length, 0);
  assertEquals(received.length, 1);
});

Deno.test("L21: a conferência não muda a organização nem a parcela", () => {
  const parsed = parseAsaasWebhookPayload(asaasBody());
  if (parsed.kind !== "FLOW") throw new Error("esperado FLOW");
  const result = reconcileWithAsaasPayment(parsed.event, apiPayment({ status: "CONFIRMED" }));
  if (!result.ok) throw new Error("esperado ok");
  assertEquals(result.event.organizationId, ORG);
  assertEquals(result.event.receivableId, INSTALLMENT);
  assertEquals(result.event.category, "PAYMENT");
});

// Valores fictícios só para teste; nenhum é credencial real.
const VAULT_KEY = "teste-chave-vault-organizacao";
const PROJECT_KEY = "teste-chave-projeto";

function fakeRpc(credentials: unknown) {
  return {
    rpc(name: string) {
      if (name !== "asaas_credentials_for") throw new Error(`rpc inesperado ${name}`);
      return Promise.resolve({ data: credentials, error: null });
    },
  };
}

function fakeEnv(values: Record<string, string>) {
  return { get: (name: string) => values[name] };
}

type ApiPayment = Awaited<ReturnType<AsaasPaymentReader["getPayment"]>>;

function reader(seen: AsaasWebhookCredentials[], result: () => Promise<ApiPayment>) {
  return (credentials: AsaasWebhookCredentials) => {
    seen.push(credentials);
    return { getPayment: () => result() };
  };
}

const API_PAYMENT: ApiPayment = {
  id: "pay_080225913252",
  status: "RECEIVED",
  billingType: "PIX",
  valueCents: 125050n,
  netValueCents: 124851n,
  externalReference: `flow:${ORG}:${INSTALLMENT}`,
  dueDate: "2026-10-15",
  paymentDate: "2026-10-16",
  deleted: false,
};

Deno.test("L21: GET usa a chave da organização no Vault e, sem ela, a do projeto", async () => {
  const seen: AsaasWebhookCredentials[] = [];
  const own = supabaseAsaasWebhookDependencies(
    fakeRpc({ apiKey: VAULT_KEY, environment: "PRODUCTION" }),
    fakeEnv({ ASAAS_API_KEY: PROJECT_KEY }),
    { asaasClient: reader(seen, async () => API_PAYMENT) },
  );
  const lookup = await own.fetchPayment(ORG, "pay_080225913252");
  assertEquals(lookup.found && lookup.payment.valueCents, 125050);
  const project = supabaseAsaasWebhookDependencies(
    fakeRpc(null),
    fakeEnv({ ASAAS_API_KEY: PROJECT_KEY }),
    { asaasClient: reader(seen, async () => API_PAYMENT) },
  );
  await project.fetchPayment(ORG, "pay_080225913252");
  assertEquals(seen, [
    { apiKey: VAULT_KEY, environment: "PRODUCTION" },
    { apiKey: PROJECT_KEY, environment: "SANDBOX" },
  ]);
});

Deno.test("L21: GET devolve não encontrado só no 404 e falha nos outros erros", async () => {
  const seen: AsaasWebhookCredentials[] = [];
  const env = fakeEnv({ ASAAS_API_KEY: PROJECT_KEY });
  const notFound = supabaseAsaasWebhookDependencies(fakeRpc(null), env, {
    asaasClient: reader(seen, async () => {
      throw Object.assign(new Error("404"), { code: "asaas_not_found" });
    }),
  });
  assertEquals(await notFound.fetchPayment(ORG, "pay_x"), { found: false });

  const down = supabaseAsaasWebhookDependencies(fakeRpc(null), env, {
    asaasClient: reader(seen, async () => {
      throw Object.assign(new Error(`falha ${PROJECT_KEY}`), { code: "asaas_unavailable" });
    }),
  });
  let message = "";
  try {
    await down.fetchPayment(ORG, "pay_x");
  } catch (error) {
    message = (error as Error).message;
  }
  assertEquals(message, "asaas_payment_check_unavailable");

  const noKey = supabaseAsaasWebhookDependencies(fakeRpc(null), fakeEnv({}), {
    asaasClient: reader(seen, async () => API_PAYMENT),
  });
  let failed = false;
  try {
    await noKey.fetchPayment(ORG, "pay_x");
  } catch {
    failed = true;
  }
  assertEquals(failed, true);
});
