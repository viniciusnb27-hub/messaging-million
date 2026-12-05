import type {
  AsaasCreatePaymentInput,
  AsaasCustomerInput,
  AsaasPayment,
} from "../_shared/asaas-client.ts";
import {
  type AsaasChargeStore,
  type AsaasClientContract,
  asaasPaymentExternalReference,
  AsaasRoutingError,
  type LocalCharge,
  type ResolvedPaymentGateway,
} from "../_shared/payment-gateway.ts";
import {
  createAsaasWebhookHandler,
  type NormalizedFlowAsaasEvent,
  supabaseAsaasWebhookDependencies,
} from "../_shared/asaas-webhook.ts";
import {
  type CreateLocalPlanChargeInput,
  type FuneralBillingDeps,
  ISSUE_PLAN_GATEWAY_CHARGES,
  issuePlanGatewayCharges,
  parsePlanGatewayCandidates,
  PlanChargeError,
  planGatewayChargeKey,
} from "./issue.ts";

// Valores fictícios só para os testes; nenhum é chave, CPF ou pessoa real.
const ORG = "19000000-0000-4000-8000-0000000000a1";
const PERSON = "19000000-0000-4000-8000-0000000000b1";
const OBLIGATION_1 = "19000000-0000-4000-8000-0000000000e1";
const OBLIGATION_2 = "19000000-0000-4000-8000-0000000000e2";

function assertEquals(actual: unknown, expected: unknown, label = "valor") {
  const a = JSON.stringify(actual, (_k, v) => (typeof v === "bigint" ? `${v}n` : v));
  const e = JSON.stringify(expected, (_k, v) => (typeof v === "bigint" ? `${v}n` : v));
  if (a !== e) throw new Error(`${label}: esperado ${e}, recebido ${a}.`);
}

function assert(condition: unknown, message: string): asserts condition {
  if (!condition) throw new Error(message);
}

class FakeAsaasError extends Error {
  constructor(
    readonly code: string,
    readonly retryable: boolean,
  ) {
    super(`fake ${code}`);
  }
}

function fakeAsaas() {
  const payments = new Map<string, AsaasPayment>();
  const calls = {
    customers: [] as AsaasCustomerInput[],
    created: [] as AsaasCreatePaymentInput[],
  };
  let failNext: Error | null = null;
  let sequence = 0;
  const client: AsaasClientContract = {
    environment: "SANDBOX",
    findOrCreateCustomer(input) {
      calls.customers.push(input);
      return Promise.resolve({ id: "cus_familia_1" });
    },
    createPayment(input) {
      calls.created.push(input);
      if (failNext) {
        const error = failNext;
        failNext = null;
        return Promise.reject(error);
      }
      const live = [...payments.values()].find(
        (item) => item.externalReference === input.externalReference && !item.deleted,
      );
      if (live) return Promise.resolve(live);
      sequence += 1;
      const created: AsaasPayment = {
        id: `pay_h19_${sequence}`,
        customer: input.customer,
        status: "PENDING",
        billingType: input.billingType,
        valueCents: input.valueCents,
        netValueCents: null,
        dueDate: input.dueDate,
        description: input.description,
        externalReference: input.externalReference,
        invoiceUrl: `https://sandbox.example/i/${sequence}`,
        bankSlipUrl: `https://sandbox.example/b/${sequence}`,
        paymentDate: null,
        deleted: false,
      };
      payments.set(created.id, created);
      return Promise.resolve(created);
    },
    getPayment(id) {
      const found = payments.get(id);
      return found
        ? Promise.resolve(found)
        : Promise.reject(new FakeAsaasError("asaas_not_found", false));
    },
    getPixQrCode(id) {
      return Promise.resolve({
        encodedImage: `qr-${id}`,
        payload: `00020126pix-${id}`,
        expirationDate: "2026-11-10 23:59:59",
      });
    },
    getBoletoIdentificationField(id) {
      return Promise.resolve({ identificationField: `23793.38128 ${id}`, barCode: `2379${id}` });
    },
    cancelPayment() {
      return Promise.resolve();
    },
  };
  return {
    client,
    calls,
    payments,
    failOnce(error: Error) {
      failNext = error;
    },
  };
}

// Banco em memória: cobrança local por chave de idempotência (como
// command_create_universal_charge) e o cliente Asaas da pessoa.
function fakeWorld(candidates: unknown) {
  const asaas = fakeAsaas();
  const charges = new Map<string, LocalCharge>();
  const byKey = new Map<string, string>();
  const localInputs: CreateLocalPlanChargeInput[] = [];
  const personCustomers = new Map<string, string>();
  let reveals = 0;
  let resolved = 0;
  const amounts: Record<string, bigint> = { [OBLIGATION_1]: 11_000n, [OBLIGATION_2]: 1_000n };

  const store: AsaasChargeStore = {
    getCharge(id) {
      const charge = charges.get(id);
      return charge ? Promise.resolve(charge) : Promise.reject(new Error("missing charge"));
    },
    listOpenCharges: () => Promise.resolve([]),
    getReceivableContext: () =>
      Promise.resolve({
        counterpartyId: null,
        householdId: "household-1",
        payerPersonId: PERSON,
        terms: { lateFeeBasisPoints: 0, lateInterestMonthlyBasisPoints: 0 },
        description: "contexto",
      }),
    getBillingCustomer: () => Promise.reject(new Error("counterparty not used")),
    saveAsaasCharge(id, input) {
      const charge = charges.get(id)!;
      charge.provider = "ASAAS";
      charge.externalId = input.externalId;
      charge.externalCustomerId = input.externalCustomerId;
      charge.status = "PENDING";
      charge.dueDate = input.dueDate;
      return Promise.resolve();
    },
    cancelCharge(id) {
      charges.get(id)!.status = "CANCELLED";
      return Promise.resolve();
    },
    getPayerBillingCustomer(_org, personId) {
      reveals += 1;
      return Promise.resolve({
        personId,
        name: "Titular Fictício",
        cpfCnpj: "12345678909",
        email: "titular@example.test",
      });
    },
    findPayerAsaasCustomer: (org, personId, env) =>
      Promise.resolve(personCustomers.get(`${org}:${personId}:${env}`) ?? null),
    savePayerAsaasCustomer(org, personId, env, customerId) {
      personCustomers.set(`${org}:${personId}:${env}`, customerId);
      return Promise.resolve();
    },
  };

  let gateway: ResolvedPaymentGateway = {
    gateway: "ASAAS",
    asaas: { apiKey: "fake-not-a-key", environment: "SANDBOX" },
  };
  const deps: FuneralBillingDeps = {
    loadCandidates: () => Promise.resolve(parsePlanGatewayCandidates(candidates)),
    resolveGateway: () => {
      resolved += 1;
      return Promise.resolve(gateway);
    },
    createLocalCharge(input) {
      localInputs.push(input);
      const existing = byKey.get(input.idempotencyKey);
      if (existing) {
        const charge = charges.get(existing)!;
        return Promise.resolve({
          chargeId: charge.id,
          amountCents: charge.amountCents,
          duplicate: true,
        });
      }
      const id = `charge-${charges.size + 1}`;
      charges.set(id, {
        id,
        organizationId: input.organizationId,
        provider: "ASAAS",
        externalId: null,
        externalCustomerId: null,
        method: input.method,
        status: "CREATED",
        amountCents: amounts[input.obligationId] ?? 500n,
        dueDate: input.chargeDueDate,
        providerPayload: {},
      });
      byKey.set(input.idempotencyKey, id);
      return Promise.resolve({
        chargeId: id,
        amountCents: charges.get(id)!.amountCents,
        duplicate: false,
      });
    },
    asaasDeps: () => Promise.resolve({ store, asaas: asaas.client }),
  };
  return {
    deps,
    asaas,
    charges,
    localInputs,
    personCustomers,
    get reveals() {
      return reveals;
    },
    get resolved() {
      return resolved;
    },
    setGateway(value: ResolvedPaymentGateway) {
      gateway = value;
    },
  };
}

function candidatesPayload(overrides: Record<string, unknown> = {}) {
  return {
    planTenant: true,
    gateway: "ASAAS",
    externalChargesEnabled: true,
    splitEnabled: false,
    leadDays: 5,
    leadDaysPending: true,
    today: "2026-11-05",
    until: "2026-11-10",
    dryRun: false,
    opened: 1,
    wouldIssue: 2,
    candidates: [
      {
        obligationId: OBLIGATION_1,
        billingAgreementId: "agreement-1",
        agreementNumber: "PLAN-000001",
        description: "Adesão 1/10",
        sequence: 1,
        dueDate: "2026-11-10",
        householdId: "household-1",
        payerPersonId: PERSON,
      },
      {
        obligationId: OBLIGATION_2,
        billingAgreementId: "agreement-1",
        agreementNumber: "PLAN-000001",
        description: "Manutenção 1",
        sequence: 1,
        dueDate: "2026-11-05",
        householdId: "household-1",
        payerPersonId: PERSON,
      },
    ],
    ...overrides,
  };
}

Deno.test("H19: lê os candidatos com segurança (item malformado fica de fora)", () => {
  const parsed = parsePlanGatewayCandidates({
    ...candidatesPayload(),
    candidates: [
      { obligationId: "não-é-uuid", dueDate: "2026-11-10" },
      { obligationId: OBLIGATION_1, dueDate: "sem data" },
      {
        obligationId: OBLIGATION_1.toUpperCase(),
        dueDate: "2026-11-10T00:00:00",
        payerPersonId: "x",
      },
    ],
  });
  assertEquals(parsed.candidates.length, 1);
  assertEquals(parsed.candidates[0]?.obligationId, OBLIGATION_1);
  assertEquals(parsed.candidates[0]?.payerPersonId, null);
  // Sem a chave explícita, nunca emite.
  assertEquals(parsePlanGatewayCandidates({ planTenant: true, gateway: "ASAAS" }).dryRun, true);
  assertEquals(
    planGatewayChargeKey(OBLIGATION_1, "2026-11-10"),
    `plan-gateway:${OBLIGATION_1}:2026-11-10`,
  );
});

Deno.test(
  "H19: empresa sem planos, sem Asaas ou com a chave desligada não emite nada",
  async () => {
    for (const [payload, status, reason] of [
      [
        { planTenant: false, skipped: "NOT_PLAN_TENANT", candidates: [] },
        "SKIPPED",
        "NOT_PLAN_TENANT",
      ],
      [
        { planTenant: true, gateway: "PAGLOG", skipped: "GATEWAY_NOT_ASAAS" },
        "SKIPPED",
        "GATEWAY_NOT_ASAAS",
      ],
      [
        candidatesPayload({
          externalChargesEnabled: false,
          dryRun: true,
          candidates: [],
          wouldIssue: 2,
        }),
        "DRY_RUN",
        "EXTERNAL_CHARGES_SWITCH_OFF",
      ],
    ] as const) {
      const world = fakeWorld(payload);
      const summary = await issuePlanGatewayCharges(world.deps, ORG);
      assertEquals(summary.status, status, "status");
      assertEquals(summary.reason, reason, "reason");
      assertEquals(world.localInputs.length, 0, "nenhuma cobrança local");
      assertEquals(world.asaas.calls.created.length, 0, "nada no Asaas");
      assertEquals(world.resolved, 0, "nem lê a credencial");
    }
    const off = await issuePlanGatewayCharges(
      fakeWorld(candidatesPayload({ externalChargesEnabled: false, dryRun: true, candidates: [] }))
        .deps,
      ORG,
    );
    assertEquals(off.wouldIssue, 2, "dryRun conta o que seria emitido");
    assertEquals(off.jobType, ISSUE_PLAN_GATEWAY_CHARGES);
  },
);

Deno.test("H19: emite o boleto/Pix do mês no Asaas para a pessoa titular", async () => {
  const world = fakeWorld(candidatesPayload());
  const summary = await issuePlanGatewayCharges(world.deps, ORG);
  assertEquals(summary.status, "DONE");
  assertEquals(summary.issued, 2);
  assertEquals(summary.leadDays, 5);
  assertEquals(summary.leadDaysPending, true);
  assertEquals(summary.splitEnabled, false);

  // Valor do motor universal (cobrança local) e chave por mensalidade.
  assertEquals(world.localInputs[0], {
    organizationId: ORG,
    obligationId: OBLIGATION_1,
    method: "BOLETO",
    asOfDate: "2026-11-05",
    chargeDueDate: "2026-11-10",
    idempotencyKey: `plan-gateway:${OBLIGATION_1}:2026-11-10`,
  });
  const [first, second] = world.asaas.calls.created;
  assert(first && second, "duas cobranças");
  assertEquals(first.externalReference, asaasPaymentExternalReference(ORG, OBLIGATION_1));
  assertEquals(first.externalReference, `flow:${ORG}:${OBLIGATION_1}`);
  assertEquals(first.valueCents, 11_000n);
  assertEquals(first.billingType, "BOLETO");
  assertEquals(first.dueDate, "2026-11-10");
  assertEquals(first.description, "PLAN-000001 — Adesão 1/10");
  assertEquals(first.customer, "cus_familia_1");
  // Vence hoje: vencimento de hoje (asaasDueDate).
  assertEquals(second.dueDate, "2026-11-05");

  // Cliente Asaas: pessoa titular, avisos do Asaas desligados, gravado uma vez.
  assertEquals(world.asaas.calls.customers.length, 1);
  assertEquals(world.asaas.calls.customers[0]?.externalReference, `flow-person:${ORG}:${PERSON}`);
  assertEquals(world.asaas.calls.customers[0]?.ensureNotificationDisabled, true);
  assertEquals(world.reveals, 1, "CPF lido uma vez só");
  assertEquals(world.personCustomers.get(`${ORG}:${PERSON}:SANDBOX`), "cus_familia_1");

  // Resultado sem dado pessoal.
  const serialized = JSON.stringify(summary);
  for (const secret of [
    "12345678909",
    "titular@example.test",
    "Titular",
    "00020126pix",
    "fake-not-a-key",
  ]) {
    assert(!serialized.includes(secret), `resultado não pode ter ${secret}`);
  }
});

Deno.test(
  "H19: rodar de novo é idempotente (mesma cobrança local e mesma cobrança Asaas)",
  async () => {
    const world = fakeWorld(candidatesPayload());
    await issuePlanGatewayCharges(world.deps, ORG);
    const again = await issuePlanGatewayCharges(world.deps, ORG);
    assertEquals(again.issued, 0);
    assertEquals(again.reused, 2);
    assertEquals(world.asaas.payments.size, 2, "nenhuma cobrança nova no Asaas");
    assertEquals(world.charges.size, 2, "nenhuma cobrança local nova");
  },
);

Deno.test("H19: cobrança encerrada não é ressuscitada; falhas não param as outras", async () => {
  const world = fakeWorld(candidatesPayload());
  await issuePlanGatewayCharges(world.deps, ORG);
  world.charges.get("charge-1")!.status = "CANCELLED";
  world.charges.get("charge-2")!.externalId = null; // nunca chegou ao Asaas
  world.charges.get("charge-2")!.status = "CREATED";
  world.asaas.payments.clear();
  world.asaas.failOnce(new FakeAsaasError("asaas_unavailable", true));
  const summary = await issuePlanGatewayCharges(world.deps, ORG);
  assertEquals(summary.closed, 1);
  assertEquals(summary.retryLater, 1);
  assertEquals(
    summary.items.map((item) => item.outcome),
    ["CHARGE_CLOSED", "RETRY_LATER"],
  );
  assertEquals(world.asaas.calls.created.length, 3, "só a mensalidade aberta foi ao Asaas");
});

Deno.test(
  "H19: erro de negócio vira FAILED com mensagem segura; sem credencial a rotina falha",
  async () => {
    const world = fakeWorld(candidatesPayload());
    world.deps.createLocalCharge = (input) =>
      input.obligationId === OBLIGATION_1
        ? Promise.reject(
            new PlanChargeError("Não foi possível registrar a cobrança da mensalidade."),
          )
        : Promise.reject(new AsaasRoutingError("Cadastro do titular sem CPF válido."));
    const summary = await issuePlanGatewayCharges(world.deps, ORG);
    assertEquals(summary.failed, 2);
    assertEquals(summary.retryLater, 0);
    assertEquals(summary.items[1]?.message, "Cadastro do titular sem CPF válido.");

    const noKey = fakeWorld(candidatesPayload());
    noKey.setGateway({ gateway: "ASAAS" });
    let failed = false;
    try {
      await issuePlanGatewayCharges(noKey.deps, ORG);
    } catch (error) {
      failed = /Credenciais do Asaas/.test(String((error as Error).message));
    }
    assert(failed, "sem credencial com a chave ligada deve falhar visível");
    assertEquals(noKey.asaas.calls.created.length, 0);
  },
);

// ---------------------------------------------------------------------------
// Webhook: a cobrança emitida pela rotina é reconhecida e vai para a baixa
// ---------------------------------------------------------------------------

Deno.test(
  "H19: webhook reconhece a mensalidade emitida e grava para a baixa universal",
  async () => {
    const world = fakeWorld(candidatesPayload());
    await issuePlanGatewayCharges(world.deps, ORG);
    const issued = world.charges.get("charge-1")!;
    const asaasPayment = world.asaas.payments.get(String(issued.externalId))!;

    const received: NormalizedFlowAsaasEvent[] = [];
    const handler = createAsaasWebhookHandler({
      verifyOrganizationToken: (organizationId) =>
        Promise.resolve(organizationId === ORG ? "MATCH" : "UNKNOWN_ORGANIZATION"),
      fallbackToken: () => undefined,
      fetchPayment: (_org, paymentId) =>
        Promise.resolve({
          found: true,
          payment: {
            id: paymentId,
            status: "RECEIVED",
            billingType: "BOLETO",
            valueCents: Number(asaasPayment.valueCents),
            netValueCents: null,
            externalReference: asaasPayment.externalReference,
            dueDate: asaasPayment.dueDate,
            paymentDate: "2026-11-09",
            deleted: false,
          },
        }),
      receive: (_org, event) => {
        received.push(event);
        return Promise.resolve({ duplicate: false, ignored: false });
      },
    });
    const response = await handler(
      new Request("https://flow.test/functions/v1/asaas-webhook", {
        method: "POST",
        headers: { "content-type": "application/json", "asaas-access-token": "token-ficticio" },
        body: JSON.stringify({
          id: "evt_h19_1",
          event: "PAYMENT_RECEIVED",
          payment: {
            object: "payment",
            id: asaasPayment.id,
            customer: asaasPayment.customer,
            value: 110,
            billingType: "BOLETO",
            status: "RECEIVED",
            dueDate: asaasPayment.dueDate,
            paymentDate: "2026-11-09",
            externalReference: asaasPayment.externalReference,
          },
        }),
      }),
    );
    assertEquals(response.status, 200);
    assertEquals(received.length, 1);
    const event = received[0]!;
    assertEquals(event.organizationId, ORG);
    assertEquals(event.receivableId, OBLIGATION_1);
    assertEquals(event.category, "PAYMENT");
    assertEquals(event.valueCents, 11_000);
    assertEquals(event.paymentId, asaasPayment.id);

    // A gravação real chama command_receive_asaas_webhook; o integration-worker
    // processa com command_process_asaas_webhook_event, que baixa a obrigação
    // universal por command_record_universal_payment (teste 119 no banco).
    const rpcCalls: Array<{ name: string; parameters: Record<string, unknown> }> = [];
    const deps = supabaseAsaasWebhookDependencies(
      {
        rpc(name, parameters) {
          rpcCalls.push({ name, parameters });
          return Promise.resolve({ data: { duplicate: false, ignored: false }, error: null });
        },
      },
      { get: () => undefined },
      { asaasClient: () => ({ getPayment: () => Promise.reject(new Error("not used")) }) },
    );
    await deps.receive(ORG, event);
    assertEquals(rpcCalls[0]?.name, "command_receive_asaas_webhook");
    assertEquals(rpcCalls[0]?.parameters, { input: { organizationId: ORG, event } });
  },
);
