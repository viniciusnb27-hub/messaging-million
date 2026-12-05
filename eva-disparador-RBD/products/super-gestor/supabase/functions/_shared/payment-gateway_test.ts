import type { AsaasCustomerInput, AsaasCreatePaymentInput, AsaasPayment } from "./asaas-client.ts";
import { decryptJson, encryptJson } from "./crypto.ts";
import {
  type AsaasChargeStore,
  type AsaasClientContract,
  AsaasRoutingError,
  asaasDueDate,
  cancelAsaasCharge,
  chargeSplitRules,
  emitAsaasCharge,
  installmentChargeDescription,
  isRetryableAsaasFailure,
  type LocalCharge,
  lateTermsFromRow,
  type PayerBillingCustomer,
  portalPaymentView,
  type ReceivableContext,
  resolvePaymentGateway,
  retireStaleAsaasCharges,
  type SaveAsaasChargeInput,
  type ServiceClientLike,
  supabaseAsaasChargeStore,
} from "./payment-gateway.ts";

// Valores fictícios só para os testes; não são chaves reais.
const FAKE_KEY = "fake-test-key-not-real";
const ORG = "00000000-0000-4000-8000-000000000001";
const INSTALLMENT = "00000000-0000-4000-8000-0000000000aa";
const COUNTERPARTY = "00000000-0000-4000-8000-0000000000cc";

function assertEquals(actual: unknown, expected: unknown, label = "value") {
  const a = JSON.stringify(actual, (_k, v) => (typeof v === "bigint" ? `${v}n` : v));
  const e = JSON.stringify(expected, (_k, v) => (typeof v === "bigint" ? `${v}n` : v));
  if (a !== e) throw new Error(`${label}: expected ${e}, received ${a}.`);
}

function assert(condition: unknown, message: string): asserts condition {
  if (!condition) throw new Error(message);
}

async function assertRejects(
  fn: () => Promise<unknown>,
  check: (error: unknown) => boolean,
  message: string,
) {
  try {
    await fn();
  } catch (error) {
    if (check(error)) return;
    throw new Error(`${message}: unexpected error ${String(error)}`);
  }
  throw new Error(`${message}: expected rejection.`);
}

type RpcReply = { data: unknown; error: { code?: string; message?: string } | null };

function rpcClient(
  replies: { app?: Record<string, RpcReply>; public?: Record<string, RpcReply> },
  calls: string[] = [],
): ServiceClientLike {
  const missing: RpcReply = { data: null, error: { code: "PGRST202", message: "not found" } };
  return {
    schema: (name: string) => ({
      rpc: (fn: string) => {
        calls.push(`${name}.${fn}`);
        return Promise.resolve(replies.app?.[fn] ?? missing);
      },
    }),
    rpc: (fn: string) => {
      calls.push(`public.${fn}`);
      return Promise.resolve(replies.public?.[fn] ?? missing);
    },
    from: () => {
      throw new Error("not used");
    },
  };
}

const noEnv = () => undefined;

Deno.test("gateway defaults to PAGLOG when the organization has no setting", async () => {
  const result = await resolvePaymentGateway(
    rpcClient({ app: { payment_gateway_for: { data: null, error: null } } }),
    ORG,
    { env: noEnv },
  );
  assertEquals(result, { gateway: "PAGLOG" });
});

Deno.test("gateway defaults to PAGLOG when the SQL functions do not exist yet", async () => {
  const calls: string[] = [];
  const result = await resolvePaymentGateway(rpcClient({}, calls), ORG, { env: noEnv });
  assertEquals(result, { gateway: "PAGLOG" });
  assertEquals(calls, ["app.payment_gateway_for", "public.payment_gateway_for"]);
});

Deno.test("ASAAS uses the partner key from the Vault", async () => {
  const calls: string[] = [];
  const result = await resolvePaymentGateway(
    rpcClient(
      {
        app: {
          payment_gateway_for: {
            data: { gateway: "ASAAS", asaasEnvironment: "SANDBOX", asaasKeyConfigured: true },
            error: null,
          },
          asaas_credentials_for: {
            data: { apiKey: FAKE_KEY, webhookToken: "fake-webhook", environment: "PRODUCTION" },
            error: null,
          },
        },
      },
      calls,
    ),
    ORG,
    { env: () => "env-key-should-not-win" },
  );
  assertEquals(result, {
    gateway: "ASAAS",
    credentialSource: "VAULT",
    asaas: { apiKey: FAKE_KEY, environment: "PRODUCTION", webhookToken: "fake-webhook" },
  });
  assertEquals(calls, ["app.payment_gateway_for", "app.asaas_credentials_for"]);
});

Deno.test("ASAAS falls back to environment variables without a Vault key", async () => {
  const env: Record<string, string> = {
    ASAAS_API_KEY: FAKE_KEY,
    ASAAS_ENVIRONMENT: "production",
  };
  const client = rpcClient({
    app: {
      payment_gateway_for: { data: { gateway: "ASAAS" }, error: null },
      asaas_credentials_for: { data: null, error: null },
    },
  });
  const result = await resolvePaymentGateway(client, ORG, { env: (name) => env[name] });
  assertEquals(result, {
    gateway: "ASAAS",
    credentialSource: "ENVIRONMENT",
    asaas: { apiKey: FAKE_KEY, environment: "PRODUCTION" },
  });

  const withoutKey = await resolvePaymentGateway(client, ORG, { env: noEnv });
  assertEquals(withoutKey, { gateway: "ASAAS" });
});

Deno.test("app functions fall back to public wrappers when the schema is not exposed", async () => {
  const notExposed: RpcReply = {
    data: null,
    error: { code: "PGRST106", message: "The schema must be one of the following: public" },
  };
  const result = await resolvePaymentGateway(
    rpcClient({
      app: { payment_gateway_for: notExposed, asaas_credentials_for: notExposed },
      public: {
        payment_gateway_for: { data: { gateway: "ASAAS" }, error: null },
        asaas_credentials_for: {
          data: { apiKey: FAKE_KEY, environment: "SANDBOX" },
          error: null,
        },
      },
    }),
    ORG,
    { env: noEnv },
  );
  assertEquals(result.gateway, "ASAAS");
  assertEquals(result.asaas?.environment, "SANDBOX");
});

Deno.test("unexpected RPC errors fail without leaking database messages", async () => {
  await assertRejects(
    () =>
      resolvePaymentGateway(
        rpcClient({
          app: {
            payment_gateway_for: {
              data: null,
              error: { code: "42501", message: `permission denied ${FAKE_KEY}` },
            },
          },
        }),
        ORG,
        { env: noEnv },
      ),
    (error) => error instanceof Error && !error.message.includes(FAKE_KEY),
    "rpc error",
  );
});

function payment(overrides: Partial<AsaasPayment> & { id: string }): AsaasPayment {
  return {
    customer: "cus_fake_1",
    status: "PENDING",
    billingType: "PIX",
    valueCents: 105_000n,
    netValueCents: null,
    dueDate: "2026-10-17",
    description: null,
    externalReference: `flow:${ORG}:${INSTALLMENT}`,
    invoiceUrl: null,
    bankSlipUrl: null,
    paymentDate: null,
    deleted: false,
    ...overrides,
  };
}

class FakeAsaasError extends Error {
  code: string;
  retryable: boolean;
  constructor(code: string, retryable: boolean) {
    super(`fake ${code}`);
    this.code = code;
    this.retryable = retryable;
  }
}

interface FakeAsaasOptions {
  payments?: AsaasPayment[];
  pixFails?: boolean;
}

// Imita o cliente da frente 1: createPayment reaproveita a cobrança viva com a
// mesma externalReference e lança asaas_reference_conflict se o valor diverge.
function fakeAsaas(options: FakeAsaasOptions = {}) {
  const payments: Record<string, AsaasPayment> = {};
  for (const item of options.payments ?? []) payments[item.id] = { ...item };
  const calls = {
    customers: [] as AsaasCustomerInput[],
    created: [] as AsaasCreatePaymentInput[],
    cancelled: [] as string[],
  };
  let sequence = 0;
  const client: AsaasClientContract = {
    findOrCreateCustomer(input) {
      calls.customers.push(input);
      return Promise.resolve({ id: "cus_fake_1" });
    },
    createPayment(input) {
      calls.created.push(input);
      const live = Object.values(payments).find(
        (item) => item.externalReference === input.externalReference && !item.deleted,
      );
      if (live) {
        if (live.valueCents !== input.valueCents) {
          return Promise.reject(new FakeAsaasError("asaas_reference_conflict", false));
        }
        return Promise.resolve(live);
      }
      sequence += 1;
      const created = payment({
        id: `pay_fake_${sequence}`,
        customer: input.customer,
        billingType: input.billingType,
        valueCents: input.valueCents,
        dueDate: input.dueDate,
        invoiceUrl: `https://sandbox.example/i/${sequence}`,
        bankSlipUrl:
          input.billingType === "BOLETO" ? `https://sandbox.example/b/${sequence}` : null,
        externalReference: input.externalReference,
      });
      payments[created.id] = created;
      return Promise.resolve(created);
    },
    getPayment(id) {
      const found = payments[id];
      if (!found) return Promise.reject(new FakeAsaasError("asaas_not_found", false));
      return Promise.resolve(found);
    },
    getPixQrCode(id) {
      if (options.pixFails) return Promise.reject(new Error("pix unavailable"));
      return Promise.resolve({
        encodedImage: `qr-${id}`,
        payload: `00020126pix-${id}`,
        expirationDate: "2026-10-18 23:59:59",
      });
    },
    getBoletoIdentificationField(id) {
      return Promise.resolve({
        identificationField: `23793.38128 ${id}`,
        barCode: `2379${id}`,
      });
    },
    cancelPayment(id) {
      calls.cancelled.push(id);
      const found = payments[id];
      if (found) {
        found.deleted = true;
        found.status = "DELETED";
      }
      return Promise.resolve();
    },
  };
  return { client, calls, payments };
}

function localCharge(overrides: Partial<LocalCharge> = {}): LocalCharge {
  return {
    id: "charge-1",
    organizationId: ORG,
    provider: "PAGLOG",
    externalId: null,
    externalCustomerId: null,
    method: "PIX",
    status: "CREATED",
    amountCents: 105_000n,
    dueDate: "2026-10-17",
    providerPayload: {},
    ...overrides,
  };
}

function fakeStore(charges: LocalCharge[], context?: Partial<ReceivableContext>) {
  const byId = new Map(charges.map((charge) => [charge.id, charge]));
  const saved: Array<{ chargeId: string; input: SaveAsaasChargeInput }> = [];
  const cancelled: string[] = [];
  const store: AsaasChargeStore = {
    getCharge(chargeId) {
      const charge = byId.get(chargeId);
      if (!charge) return Promise.reject(new Error("missing charge"));
      return Promise.resolve(charge);
    },
    listOpenCharges() {
      return Promise.resolve(
        [...byId.values()].filter((charge) =>
          ["CREATED", "REGISTERED", "PENDING"].includes(charge.status),
        ),
      );
    },
    getReceivableContext() {
      return Promise.resolve({
        counterpartyId: COUNTERPARTY,
        terms: { lateFeeBasisPoints: 200, lateInterestMonthlyBasisPoints: 100 },
        description: "Parcela 3",
        ...context,
      });
    },
    getBillingCustomer(_organizationId, counterpartyId) {
      return Promise.resolve({
        counterpartyId,
        name: "Cliente Teste",
        cpfCnpj: "11144477735",
        email: "cliente@example.com",
      });
    },
    saveAsaasCharge(chargeId, input) {
      saved.push({ chargeId, input });
      const charge = byId.get(chargeId);
      if (charge) {
        charge.provider = "ASAAS";
        charge.externalId = input.externalId;
        charge.externalCustomerId = input.externalCustomerId;
        charge.status = "PENDING";
      }
      return Promise.resolve();
    },
    cancelCharge(chargeId) {
      cancelled.push(chargeId);
      const charge = byId.get(chargeId);
      if (charge) charge.status = "CANCELLED";
      return Promise.resolve();
    },
  };
  return { store, saved, cancelled };
}

const baseEmit = {
  organizationId: ORG,
  receivableSource: "LEGACY_ASSET" as const,
  receivableId: INSTALLMENT,
  chargeId: "charge-1",
  method: "PIX" as const,
  amountCents: 105_000n,
  dueDate: "2026-10-17",
  idempotencyKey: "public-copy:req-1",
  lateFeeAlreadyApplied: false,
};

Deno.test("emits a Pix charge with native fine and interest from the charge terms", async () => {
  const asaas = fakeAsaas();
  const { store, saved } = fakeStore([localCharge()]);
  const result = await emitAsaasCharge({ store, asaas: asaas.client }, baseEmit);

  assertEquals(asaas.calls.customers[0]?.externalReference, `flow-customer:${ORG}:${COUNTERPARTY}`);
  assertEquals(asaas.calls.customers[0]?.cpfCnpj, "11144477735");
  const created = asaas.calls.created[0];
  assert(created, "payment created");
  assertEquals(created.billingType, "PIX");
  assertEquals(created.valueCents, 105_000n);
  assertEquals(created.dueDate, "2026-10-17");
  assertEquals(created.externalReference, `flow:${ORG}:${INSTALLMENT}`);
  assertEquals(created.fineBasisPoints, 200);
  assertEquals(created.interestMonthlyBasisPoints, 100);
  assertEquals(created.discountBasisPoints, undefined);
  assertEquals(created.idempotencyKey, "flow-charge:charge-1");

  assertEquals(result.reused, false);
  assertEquals(result.externalId, "pay_fake_1");
  assertEquals(result.pixCopyPaste, "00020126pix-pay_fake_1");
  assertEquals(result.pixQrCodeImage, "qr-pay_fake_1");
  assertEquals(result.amountCents, "105000");
  assertEquals(saved[0]?.input.externalId, "pay_fake_1");
  assertEquals(saved[0]?.input.externalCustomerId, "cus_fake_1");
});

Deno.test(
  "overdue boleto keeps interest, skips the fine already charged, returns the digitable line",
  async () => {
    const asaas = fakeAsaas({ pixFails: true });
    const { store } = fakeStore([localCharge({ method: "BOLETO" })]);
    const result = await emitAsaasCharge(
      { store, asaas: asaas.client },
      { ...baseEmit, method: "BOLETO", lateFeeAlreadyApplied: true },
    );
    const created = asaas.calls.created[0];
    assert(created, "payment created");
    assertEquals(created.billingType, "BOLETO");
    assertEquals(created.fineBasisPoints, undefined);
    assertEquals(created.interestMonthlyBasisPoints, 100);
    assertEquals(result.boletoDigitableLine, "23793.38128 pay_fake_1");
    assertEquals(result.paymentUrl, "https://sandbox.example/b/1");
    assertEquals(result.pixCopyPaste, undefined);
  },
);

Deno.test("Pix without copy-and-paste from Asaas is an error", async () => {
  const asaas = fakeAsaas({ pixFails: true });
  const { store } = fakeStore([localCharge()]);
  await assertRejects(
    () => emitAsaasCharge({ store, asaas: asaas.client }, baseEmit),
    (error) => error instanceof Error && /pix/i.test(error.message),
    "pix failure",
  );
});

Deno.test("reuses the open Asaas charge of the same installment and amount", async () => {
  const asaas = fakeAsaas({ payments: [payment({ id: "pay_existing", status: "OVERDUE" })] });
  const { store, saved } = fakeStore([
    localCharge({
      provider: "ASAAS",
      externalId: "pay_existing",
      externalCustomerId: "cus_old",
      status: "PENDING",
    }),
  ]);
  const result = await emitAsaasCharge({ store, asaas: asaas.client }, baseEmit);
  assertEquals(result.reused, true);
  assertEquals(result.externalId, "pay_existing");
  assertEquals(result.pixCopyPaste, "00020126pix-pay_existing");
  assertEquals(asaas.calls.created.length, 0);
  assertEquals(asaas.calls.customers.length, 0);
  assertEquals(saved[0]?.input.externalCustomerId, "cus_old");
});

Deno.test("refuses to reissue an installment already paid in Asaas", async () => {
  const asaas = fakeAsaas({ payments: [payment({ id: "pay_paid", status: "RECEIVED" })] });
  const { store } = fakeStore([
    localCharge({ provider: "ASAAS", externalId: "pay_paid", status: "PENDING" }),
  ]);
  await assertRejects(
    () => emitAsaasCharge({ store, asaas: asaas.client }, baseEmit),
    (error) => error instanceof AsaasRoutingError,
    "paid",
  );
  assertEquals(asaas.calls.created.length, 0);
});

Deno.test("paid charge returned by externalReference reuse is refused", async () => {
  const asaas = fakeAsaas({ payments: [payment({ id: "pay_orphan", status: "CONFIRMED" })] });
  const { store, saved } = fakeStore([localCharge()]);
  await assertRejects(
    () => emitAsaasCharge({ store, asaas: asaas.client }, baseEmit),
    (error) => error instanceof AsaasRoutingError,
    "orphan paid",
  );
  assertEquals(saved.length, 0);
});

Deno.test("reference conflict from the client becomes a clear portal error", async () => {
  const asaas = fakeAsaas({ payments: [payment({ id: "pay_orphan", valueCents: 99_000n })] });
  const { store } = fakeStore([localCharge()]);
  await assertRejects(
    () => emitAsaasCharge({ store, asaas: asaas.client }, baseEmit),
    (error) => error instanceof AsaasRoutingError && /valor diferente/.test(error.message),
    "conflict",
  );
});

Deno.test(
  "replaces an Asaas charge removed at the gateway with a new idempotency key",
  async () => {
    const asaas = fakeAsaas({
      payments: [payment({ id: "pay_gone", status: "DELETED", deleted: true })],
    });
    const { store } = fakeStore([
      localCharge({ provider: "ASAAS", externalId: "pay_gone", status: "PENDING" }),
    ]);
    const result = await emitAsaasCharge({ store, asaas: asaas.client }, baseEmit);
    assertEquals(result.reused, false);
    assertEquals(result.externalId, "pay_fake_1");
    assertEquals(asaas.calls.created[0]?.idempotencyKey, "flow-charge:charge-1:replaces:pay_gone");
  },
);

Deno.test("local charge with another amount is rejected", async () => {
  const asaas = fakeAsaas();
  const { store } = fakeStore([localCharge({ amountCents: 1n })]);
  await assertRejects(
    () => emitAsaasCharge({ store, asaas: asaas.client }, baseEmit),
    (error) => error instanceof Error && /divergiu/.test(error.message),
    "amount",
  );
});

Deno.test("missing customer is a business error", async () => {
  const asaas = fakeAsaas();
  const { store } = fakeStore([localCharge()], { counterpartyId: null });
  await assertRejects(
    () => emitAsaasCharge({ store, asaas: asaas.client }, baseEmit),
    (error) => error instanceof AsaasRoutingError,
    "customer",
  );
});

Deno.test(
  "retires unpaid Asaas charges with another amount or method, keeps the same one",
  async () => {
    const asaas = fakeAsaas({
      payments: [
        payment({ id: "pay_old", status: "OVERDUE", valueCents: 100_000n }),
        payment({ id: "pay_boleto", status: "PENDING", billingType: "BOLETO" }),
      ],
    });
    const { store, cancelled } = fakeStore([
      localCharge({
        id: "old",
        provider: "ASAAS",
        externalId: "pay_old",
        status: "PENDING",
        amountCents: 100_000n,
      }),
      localCharge({
        id: "other-method",
        provider: "ASAAS",
        externalId: "pay_boleto",
        status: "PENDING",
        method: "BOLETO",
      }),
      localCharge({ id: "never-sent", amountCents: 99_000n }),
      localCharge({ id: "never-sent-boleto", method: "BOLETO", amountCents: 99_000n }),
      localCharge({ id: "same", provider: "ASAAS", externalId: "pay_same", status: "PENDING" }),
    ]);
    const result = await retireStaleAsaasCharges(
      { store, asaas: asaas.client },
      { ...baseEmit, amountCents: 105_000n },
    );
    assertEquals(result, ["old", "other-method", "never-sent"]);
    assertEquals(cancelled, ["old", "other-method", "never-sent"]);
    assertEquals(asaas.calls.cancelled, ["pay_old", "pay_boleto"]);
  },
);

Deno.test("does not cancel a charge paid, in analysis or open in another gateway", async () => {
  for (const status of ["CONFIRMED", "AWAITING_RISK_ANALYSIS"]) {
    const asaas = fakeAsaas({ payments: [payment({ id: "pay_x", status, valueCents: 1n })] });
    const { store, cancelled } = fakeStore([
      localCharge({ provider: "ASAAS", externalId: "pay_x", status: "PENDING", amountCents: 1n }),
    ]);
    await assertRejects(
      () => retireStaleAsaasCharges({ store, asaas: asaas.client }, baseEmit),
      (error) => error instanceof AsaasRoutingError,
      `stale ${status}`,
    );
    assertEquals(asaas.calls.cancelled.length, 0);
    assertEquals(cancelled.length, 0);
  }

  const paglog = fakeAsaas();
  const paglogStore = fakeStore([
    localCharge({ provider: "PAGLOG", externalId: "pg_1", status: "PENDING", amountCents: 1n }),
  ]);
  await assertRejects(
    () => retireStaleAsaasCharges({ store: paglogStore.store, asaas: paglog.client }, baseEmit),
    (error) => error instanceof AsaasRoutingError,
    "paglog stale",
  );
  assertEquals(paglogStore.cancelled.length, 0);
});

Deno.test("cancelling a charge cancels it in Asaas and locally", async () => {
  const asaas = fakeAsaas({ payments: [payment({ id: "pay_dep", status: "OVERDUE" })] });
  const { store, cancelled } = fakeStore([
    localCharge({ id: "dep", provider: "ASAAS", externalId: "pay_dep", status: "PENDING" }),
  ]);
  const outcome = await cancelAsaasCharge(
    { store, asaas: asaas.client },
    { organizationId: ORG, chargeId: "dep" },
  );
  assertEquals(outcome, "CANCELLED_IN_GATEWAY");
  assertEquals(asaas.calls.cancelled, ["pay_dep"]);
  assertEquals(cancelled, ["dep"]);

  // Repetir (retry do outbox) não chama o Asaas de novo.
  assertEquals(
    await cancelAsaasCharge(
      { store, asaas: asaas.client },
      { organizationId: ORG, chargeId: "dep" },
    ),
    "NOT_OPEN",
  );
  assertEquals(asaas.calls.cancelled.length, 1);
});

Deno.test(
  "cancelling a charge never sent or already gone only touches the local charge",
  async () => {
    const local = fakeStore([localCharge({ id: "never-sent" })]);
    assertEquals(
      await cancelAsaasCharge(
        { store: local.store, asaas: null },
        { organizationId: ORG, chargeId: "never-sent" },
      ),
      "CANCELLED_LOCALLY",
    );
    assertEquals(local.cancelled, ["never-sent"]);

    for (const [id, payments] of [
      ["deleted", [payment({ id: "pay_deleted", status: "PENDING", deleted: true })]],
      ["missing", []],
    ] as const) {
      const asaas = fakeAsaas({ payments: [...payments] });
      const { store, cancelled } = fakeStore([
        localCharge({ id, provider: "ASAAS", externalId: `pay_${id}`, status: "PENDING" }),
      ]);
      assertEquals(
        await cancelAsaasCharge(
          { store, asaas: asaas.client },
          { organizationId: ORG, chargeId: id },
        ),
        "ALREADY_CLOSED_IN_GATEWAY",
      );
      assertEquals(asaas.calls.cancelled.length, 0);
      assertEquals(cancelled, [id]);
    }
  },
);

Deno.test("cancelling a paid, in-analysis, foreign or Paglog charge is refused", async () => {
  for (const status of ["RECEIVED", "AWAITING_RISK_ANALYSIS"]) {
    const asaas = fakeAsaas({ payments: [payment({ id: "pay_x", status })] });
    const { store, cancelled } = fakeStore([
      localCharge({ provider: "ASAAS", externalId: "pay_x", status: "PENDING" }),
    ]);
    await assertRejects(
      () =>
        cancelAsaasCharge(
          { store, asaas: asaas.client },
          { organizationId: ORG, chargeId: "charge-1" },
        ),
      (error) => error instanceof AsaasRoutingError,
      `cancel ${status}`,
    );
    assertEquals(asaas.calls.cancelled.length, 0);
    assertEquals(cancelled.length, 0);
  }

  const paglog = fakeStore([
    localCharge({ provider: "PAGLOG", externalId: "pg_1", status: "PENDING" }),
  ]);
  await assertRejects(
    () =>
      cancelAsaasCharge(
        { store: paglog.store, asaas: fakeAsaas().client },
        { organizationId: ORG, chargeId: "charge-1" },
      ),
    (error) => error instanceof AsaasRoutingError,
    "cancel paglog",
  );

  const noCredentials = fakeStore([
    localCharge({ provider: "ASAAS", externalId: "pay_y", status: "PENDING" }),
  ]);
  await assertRejects(
    () =>
      cancelAsaasCharge(
        { store: noCredentials.store, asaas: null },
        { organizationId: ORG, chargeId: "charge-1" },
      ),
    (error) => error instanceof AsaasRoutingError,
    "cancel without credentials",
  );

  const foreign = fakeStore([localCharge({ organizationId: "outra-org" })]);
  await assertRejects(
    () =>
      cancelAsaasCharge(
        { store: foreign.store, asaas: null },
        { organizationId: ORG, chargeId: "charge-1" },
      ),
    (error) => error instanceof AsaasRoutingError,
    "cancel foreign charge",
  );
  assertEquals(
    foreign.cancelled.length + paglog.cancelled.length + noCredentials.cancelled.length,
    0,
  );
});

Deno.test("retry policy: business and non-retryable Asaas errors are final", () => {
  assertEquals(isRetryableAsaasFailure(new AsaasRoutingError("x")), false);
  assertEquals(isRetryableAsaasFailure(new FakeAsaasError("asaas_unauthorized", false)), false);
  assertEquals(isRetryableAsaasFailure(new FakeAsaasError("asaas_unavailable", true)), true);
  assertEquals(isRetryableAsaasFailure(new Error("network")), true);
});

Deno.test("late terms prefer the monthly rate and fall back to the legacy daily rate", () => {
  assertEquals(lateTermsFromRow({ late_fee_basis_points: 200, daily_interest_basis_points: 3 }), {
    lateFeeBasisPoints: 200,
    lateInterestMonthlyBasisPoints: 90,
  });
  assertEquals(
    lateTermsFromRow({
      late_fee_basis_points: 200,
      daily_interest_basis_points: 3,
      terms_snapshot: { lateInterestMonthlyBasisPoints: 100 },
    }),
    { lateFeeBasisPoints: 200, lateInterestMonthlyBasisPoints: 100 },
  );
  assertEquals(lateTermsFromRow({ late_interest_monthly_basis_points: 150, terms_snapshot: {} }), {
    lateFeeBasisPoints: 0,
    lateInterestMonthlyBasisPoints: 150,
  });
});

Deno.test("late terms of a legacy DAILY_SIMPLE plan use the daily rate x30", () => {
  assertEquals(
    lateTermsFromRow({
      late_fee_basis_points: 200,
      late_interest_mode: "DAILY_SIMPLE",
      late_interest_monthly_basis_points: 0,
      daily_interest_basis_points: 3,
    }),
    { lateFeeBasisPoints: 200, lateInterestMonthlyBasisPoints: 90 },
  );
  assertEquals(
    lateTermsFromRow({
      late_fee_basis_points: 200,
      late_interest_mode: "MONTHLY_PRO_RATA",
      late_interest_monthly_basis_points: 100,
      daily_interest_basis_points: 0,
    }),
    { lateFeeBasisPoints: 200, lateInterestMonthlyBasisPoints: 100 },
  );
});

Deno.test("charge description covers standalone charges and early payoff", () => {
  assertEquals(
    installmentChargeDescription(
      { schedule_type: "STANDALONE_CHARGE", description: "Multa AIT 123", installment_count: 1 },
      { sequence: 1, installment_kind: "REGULAR" },
    ),
    "Multa AIT 123",
  );
  assertEquals(
    installmentChargeDescription(
      { schedule_type: "STANDALONE_CHARGE", description: "Avaria", installment_count: 3 },
      { sequence: 2, installment_kind: "REGULAR" },
    ),
    "Avaria — parcela 2",
  );
  assertEquals(
    installmentChargeDescription(
      { schedule_type: "VEHICLE_SALE" },
      { sequence: 7, installment_kind: "EARLY_PAYOFF" },
    ),
    "Quitação antecipada",
  );
  assertEquals(
    installmentChargeDescription({ schedule_type: "VEHICLE_SALE" }, { sequence: 3 }),
    "Parcela 3",
  );
});

Deno.test("Asaas due date keeps a future installment due date, otherwise today", () => {
  assertEquals(asaasDueDate("2026-11-10", "2026-10-17"), "2026-11-10");
  assertEquals(asaasDueDate("2026-10-01", "2026-10-17"), "2026-10-17");
  assertEquals(asaasDueDate(null, "2026-10-17"), "2026-10-17");
});

// Cliente Supabase em memória com o subconjunto do query builder usado pelo store.
function memoryClient(tables: Record<string, Array<Record<string, unknown>>>) {
  const updates: Array<{ table: string; values: Record<string, unknown> }> = [];
  function builder(table: string) {
    const filters: Array<(row: Record<string, unknown>) => boolean> = [];
    let pendingUpdate: Record<string, unknown> | null = null;
    const rows = () => (tables[table] ?? []).filter((row) => filters.every((f) => f(row)));
    const query = {
      select: () => query,
      eq: (column: string, value: unknown) => {
        filters.push((row) => row[column] === value);
        return query;
      },
      in: (column: string, values: unknown[]) => {
        filters.push((row) => values.includes(row[column]));
        return query;
      },
      update: (values: Record<string, unknown>) => {
        pendingUpdate = values;
        return query;
      },
      single: () => {
        const found = rows();
        return Promise.resolve(
          found.length === 1
            ? { data: found[0], error: null }
            : { data: null, error: { message: "not single" } },
        );
      },
      maybeSingle: () => Promise.resolve({ data: rows()[0] ?? null, error: null }),
      then: (resolve: (value: unknown) => unknown) => {
        if (pendingUpdate) {
          for (const row of rows()) Object.assign(row, pendingUpdate);
          updates.push({ table, values: pendingUpdate });
          return Promise.resolve({ data: null, error: null }).then(resolve);
        }
        return Promise.resolve({ data: rows(), error: null }).then(resolve);
      },
    };
    return query;
  }
  const client: ServiceClientLike = {
    rpc: () => Promise.resolve({ data: null, error: null }),
    from: (table: string) => builder(table),
  };
  return { client, updates };
}

Deno.test("Supabase store decrypts the customer and stores Asaas data encrypted", async () => {
  const key = "test-encryption-key";
  const tables = {
    counterparties: [
      {
        id: COUNTERPARTY,
        organization_id: ORG,
        display_name: "Cliente",
        legal_name: "Cliente Teste Ltda",
        encrypted_private_data: await encryptJson(
          { identifier: "11.222.333/0001-81", identifierType: "CNPJ" },
          key,
        ),
        billing_email_ciphertext: await encryptJson({ value: "fin@example.com" }, key),
        billing_contact_ciphertext: await encryptJson({ value: "(48) 99999-0000" }, key),
      },
    ],
    charges: [{ id: "charge-1", organization_id: ORG, provider: "PAGLOG", status: "CREATED" }],
    receivable_installments: [
      { id: INSTALLMENT, organization_id: ORG, sequence: 3, receivable_plan_id: "plan-1" },
    ],
    receivable_plans: [
      {
        id: "plan-1",
        organization_id: ORG,
        counterparty_id: COUNTERPARTY,
        late_fee_basis_points: 200,
        daily_interest_basis_points: 0,
        terms_snapshot: { lateInterestMonthlyBasisPoints: 100 },
      },
    ],
  };
  const { client } = memoryClient(tables);
  const store = supabaseAsaasChargeStore(client, key);

  const customer = await store.getBillingCustomer(ORG, COUNTERPARTY);
  assertEquals(customer, {
    counterpartyId: COUNTERPARTY,
    name: "Cliente Teste Ltda",
    cpfCnpj: "11222333000181",
    email: "fin@example.com",
    mobilePhone: "48999990000",
  });

  const context = await store.getReceivableContext({
    organizationId: ORG,
    receivableSource: "LEGACY_ASSET",
    receivableId: INSTALLMENT,
  });
  assertEquals(context.counterpartyId, COUNTERPARTY);
  assertEquals(context.terms, { lateFeeBasisPoints: 200, lateInterestMonthlyBasisPoints: 100 });

  await store.saveAsaasCharge("charge-1", {
    externalId: "pay_1",
    externalCustomerId: "cus_1",
    asaasStatus: "PENDING",
    dueDate: "2026-10-17",
    externalReference: `flow:${ORG}:${INSTALLMENT}`,
    billingType: "PIX",
    paymentUrl: "https://sandbox.example/i/1",
    pixCopyPaste: "00020126pix",
    pixQrCodeImage: "qr-image",
    pixExpiresAt: "2026-10-18 23:59:59",
  });
  const row = tables.charges[0] as Record<string, unknown>;
  assertEquals(row.provider, "ASAAS");
  assertEquals(row.external_id, "pay_1");
  assertEquals(row.status, "PENDING");
  const payload = row.provider_payload as Record<string, unknown>;
  assert(!JSON.stringify(payload).includes("00020126pix"), "pix payload must be encrypted");
  assert(!JSON.stringify(payload).includes("qr-image"), "qr code must be encrypted");
  assertEquals(
    (await decryptJson(String(row.pix_copy_paste_ciphertext), key)).value,
    "00020126pix",
  );
  assertEquals((await decryptJson(String(payload.pixQrCodeCiphertext), key)).value, "qr-image");
});

Deno.test("Supabase store rejects a customer without a valid document", async () => {
  const key = "test-encryption-key";
  const { client } = memoryClient({
    counterparties: [
      {
        id: COUNTERPARTY,
        organization_id: ORG,
        display_name: "Sem documento",
        encrypted_private_data: null,
      },
    ],
  });
  await assertRejects(
    () => supabaseAsaasChargeStore(client, key).getBillingCustomer(ORG, COUNTERPARTY),
    (error) => error instanceof AsaasRoutingError,
    "document",
  );
});

Deno.test("portal payment view has the same shape for ASAAS and PAGLOG", () => {
  const snapshot = {
    originalAmountCents: "100000",
    discountCents: "0",
    lateFeeCents: "2000",
    interestCents: "3000",
    updatedAmountCents: "105000",
  };
  assertEquals(
    portalPaymentView({
      gateway: "ASAAS",
      installmentId: INSTALLMENT,
      dueDate: "2026-10-17",
      snapshot,
      totalCents: "105000",
      pixPayload: "00020126pix",
      pixEncodedImage: "iVBORw0KGgo=",
      pixExpiresAt: "2026-10-18 23:59:59",
      boletoIdentificationField: "23793.38128",
      boletoBarCode: "2379",
      bankSlipUrl: "https://sandbox.example/b/1",
      invoiceUrl: "https://sandbox.example/i/1",
    }),
    {
      gateway: "ASAAS",
      installmentId: INSTALLMENT,
      dueDate: "2026-10-17",
      amounts: {
        originalCents: "100000",
        discountCents: "0",
        lateFeeCents: "2000",
        lateInterestCents: "3000",
        totalCents: "105000",
      },
      pix: {
        payload: "00020126pix",
        encodedImage: "iVBORw0KGgo=",
        expiresAt: "2026-10-18 23:59:59",
      },
      boleto: {
        identificationField: "23793.38128",
        barCode: "2379",
        bankSlipUrl: "https://sandbox.example/b/1",
      },
      invoiceUrl: "https://sandbox.example/i/1",
    },
  );
  assertEquals(
    portalPaymentView({
      gateway: "PAGLOG",
      installmentId: INSTALLMENT,
      dueDate: "2026-10-17T00:00:00Z",
      snapshot: { updatedAmountCents: 105000 },
      boletoIdentificationField: "34191000",
    }),
    {
      gateway: "PAGLOG",
      installmentId: INSTALLMENT,
      dueDate: "2026-10-17",
      amounts: {
        originalCents: "0",
        discountCents: "0",
        lateFeeCents: "0",
        lateInterestCents: "0",
        totalCents: "105000",
      },
      boleto: { identificationField: "34191000" },
    },
  );
});

// ---------------------------------------------------------------------------
// H19: família sem counterparty (pessoa titular), split desligado
// ---------------------------------------------------------------------------

const PERSON = "00000000-0000-4000-8000-0000000000dd";
const OBLIGATION = "00000000-0000-4000-8000-0000000000ee";

function payerStore(options: { savedCustomer?: string } = {}) {
  const base = fakeStore([localCharge({ method: "BOLETO", amountCents: 11_000n })], {
    counterpartyId: null,
    householdId: "household-1",
    payerPersonId: PERSON,
    terms: { lateFeeBasisPoints: 0, lateInterestMonthlyBasisPoints: 0 },
    description: "PLAN-1 — Mensalidade 1",
  });
  const calls = { payer: 0, found: 0, saved: [] as string[], stale: [] as string[] };
  const mapping = new Map<string, string>();
  if (options.savedCustomer) mapping.set(`${ORG}:${PERSON}:SANDBOX`, options.savedCustomer);
  const store: AsaasChargeStore = {
    ...base.store,
    getPayerBillingCustomer(_organizationId, personId): Promise<PayerBillingCustomer> {
      calls.payer += 1;
      return Promise.resolve({
        personId,
        name: "Titular Fictício",
        cpfCnpj: "12345678909",
        email: "titular@example.test",
      });
    },
    findPayerAsaasCustomer(organizationId, personId, environment) {
      calls.found += 1;
      return Promise.resolve(mapping.get(`${organizationId}:${personId}:${environment}`) ?? null);
    },
    savePayerAsaasCustomer(organizationId, personId, environment, customerId) {
      calls.saved.push(`${environment}:${customerId}`);
      mapping.set(`${organizationId}:${personId}:${environment}`, customerId);
      return Promise.resolve();
    },
    markPayerAsaasCustomerStale(organizationId, personId, environment, customerId) {
      calls.stale.push(customerId);
      mapping.delete(`${organizationId}:${personId}:${environment}`);
      return Promise.resolve();
    },
  };
  return { store, calls, saved: base.saved, mapping };
}

const familyEmit = {
  organizationId: ORG,
  receivableSource: "UNIVERSAL" as const,
  receivableId: OBLIGATION,
  chargeId: "charge-1",
  method: "BOLETO" as const,
  amountCents: 11_000n,
  dueDate: "2026-11-10",
  idempotencyKey: `plan-gateway:${OBLIGATION}:2026-11-10`,
  lateFeeAlreadyApplied: false,
};

Deno.test(
  "H19: family charge creates the Asaas customer from the holder and stores it",
  async () => {
    const asaas = fakeAsaas();
    const client = { ...asaas.client, environment: "SANDBOX" as const };
    const { store, calls, saved } = payerStore();
    const result = await emitAsaasCharge({ store, asaas: client }, familyEmit);

    const customer = asaas.calls.customers[0];
    assert(customer, "customer created");
    assertEquals(customer.externalReference, `flow-person:${ORG}:${PERSON}`);
    assertEquals(customer.cpfCnpj, "12345678909");
    assertEquals(customer.name, "Titular Fictício");
    assertEquals(customer.email, "titular@example.test");
    assertEquals(customer.ensureNotificationDisabled, true);
    assertEquals(customer.mobilePhone, undefined);
    assertEquals(calls.saved, ["SANDBOX:cus_fake_1"]);

    const created = asaas.calls.created[0];
    assert(created, "payment created");
    assertEquals(created.externalReference, `flow:${ORG}:${OBLIGATION}`);
    assertEquals(created.billingType, "BOLETO");
    assertEquals(created.valueCents, 11_000n);
    assertEquals(created.dueDate, "2026-11-10");
    assertEquals(created.description, "PLAN-1 — Mensalidade 1");
    assertEquals(created.fineBasisPoints, undefined);
    assertEquals(created.interestMonthlyBasisPoints, undefined);
    assertEquals(result.externalId, "pay_fake_1");
    assertEquals(saved[0]?.input.externalCustomerId, "cus_fake_1");
    assertEquals(saved[0]?.input.externalReference, `flow:${ORG}:${OBLIGATION}`);
  },
);

Deno.test("H19: stored holder customer is reused without reading the CPF again", async () => {
  const asaas = fakeAsaas();
  const client = { ...asaas.client, environment: "SANDBOX" as const };
  const { store, calls } = payerStore({ savedCustomer: "cus_saved_1" });
  await emitAsaasCharge({ store, asaas: client }, familyEmit);
  assertEquals(calls.payer, 0, "no CPF reveal");
  assertEquals(asaas.calls.customers.length, 0);
  assertEquals(asaas.calls.created[0]?.customer, "cus_saved_1");
});

Deno.test("H19: holder customer removed in Asaas is marked stale and recreated once", async () => {
  const asaas = fakeAsaas();
  let first = true;
  const client: AsaasClientContract = {
    ...asaas.client,
    environment: "SANDBOX",
    createPayment(input) {
      if (first && input.customer === "cus_gone") {
        first = false;
        return Promise.reject(
          Object.assign(new FakeAsaasError("asaas_request_rejected", false), {
            providerErrors: [{ code: "invalid_customer", description: "Cliente inválido" }],
          }),
        );
      }
      return asaas.client.createPayment(input);
    },
  };
  const { store, calls } = payerStore({ savedCustomer: "cus_gone" });
  const result = await emitAsaasCharge({ store, asaas: client }, familyEmit);
  assertEquals(calls.stale, ["cus_gone"]);
  assertEquals(calls.payer, 1);
  assertEquals(calls.saved, ["SANDBOX:cus_fake_1"]);
  assertEquals(result.externalId, "pay_fake_1");
});

Deno.test("H19: without environment the holder customer is not stored", async () => {
  const asaas = fakeAsaas();
  const { store, calls } = payerStore();
  await emitAsaasCharge({ store, asaas: asaas.client }, familyEmit);
  assertEquals(calls.found, 0);
  assertEquals(calls.saved, []);
  assertEquals(asaas.calls.customers.length, 1);
});

Deno.test("H19: family without holder or store support stays a business error", async () => {
  const asaas = fakeAsaas();
  const noPayer = payerStore();
  const store: AsaasChargeStore = {
    ...noPayer.store,
    getReceivableContext: () =>
      Promise.resolve({
        counterpartyId: null,
        payerPersonId: null,
        terms: { lateFeeBasisPoints: 0, lateInterestMonthlyBasisPoints: 0 },
        description: "x",
      }),
  };
  await assertRejects(
    () => emitAsaasCharge({ store, asaas: asaas.client }, familyEmit),
    (error) => error instanceof AsaasRoutingError,
    "no holder",
  );
  // Store antigo (sem os métodos da pessoa): mesma mensagem de antes.
  const legacy = fakeStore([localCharge({ method: "BOLETO", amountCents: 11_000n })], {
    counterpartyId: null,
    payerPersonId: PERSON,
  });
  await assertRejects(
    () => emitAsaasCharge({ store: legacy.store, asaas: asaas.client }, familyEmit),
    (error) => error instanceof AsaasRoutingError && /incompleto/.test(String(error.message)),
    "legacy store",
  );
});

Deno.test("H19: split stays off; an extension that returns rules is refused", async () => {
  assertEquals(
    chargeSplitRules({
      organizationId: ORG,
      receivableSource: "UNIVERSAL",
      receivableId: OBLIGATION,
    }),
    [],
  );
  const asaas = fakeAsaas();
  const { store } = payerStore();
  await assertRejects(
    () =>
      emitAsaasCharge(
        { store, asaas: asaas.client, splitRules: () => [{ walletId: "wallet-fake" }] },
        familyEmit,
      ),
    (error) => error instanceof AsaasRoutingError,
    "split",
  );
  assertEquals(asaas.calls.created.length, 0);
});

// Cliente Supabase em memória com rpc e upsert, sobre o memoryClient acima.
function familyClient(
  tables: Record<string, Array<Record<string, unknown>>>,
  rpcReplies: Record<string, unknown>,
  rpcCalls: Array<{ fn: string; args: Record<string, unknown> }>,
): ServiceClientLike {
  const base = memoryClient(tables);
  return {
    rpc: (fn: string, args: Record<string, unknown>) => {
      rpcCalls.push({ fn, args });
      return Promise.resolve(
        fn in rpcReplies
          ? { data: rpcReplies[fn], error: null }
          : { data: null, error: { message: "missing" } },
      );
    },
    from: (table: string) => {
      const query = base.client.from(table);
      return Object.assign(query, {
        upsert: (row: Record<string, unknown>, options: { onConflict: string }) => {
          const keys = options.onConflict.split(",");
          const list = (tables[table] ??= []);
          const existing = list.find((item) => keys.every((key) => item[key] === row[key]));
          if (existing) Object.assign(existing, row);
          else list.push({ ...row });
          return Promise.resolve({ data: null, error: null });
        },
      });
    },
  };
}

Deno.test(
  "H19: Supabase store resolves the holder, reveals the CPF and stores the customer",
  async () => {
    const key = "test-encryption-key";
    const tables: Record<string, Array<Record<string, unknown>>> = {
      receivable_obligations: [
        {
          id: OBLIGATION,
          organization_id: ORG,
          sequence: 1,
          description: "Mensalidade 1",
          billing_agreement_id: "agreement-1",
        },
      ],
      billing_agreements: [
        {
          id: "agreement-1",
          organization_id: ORG,
          number: "PLAN-1",
          counterparty_id: null,
          household_id: "household-1",
          late_fee_basis_points: 0,
          terms_snapshot: {},
        },
      ],
      households: [{ id: "household-1", organization_id: ORG, primary_person_id: PERSON }],
      people: [
        { id: PERSON, organization_id: ORG, full_name: "Titular Fictício", status: "ACTIVE" },
      ],
      person_contacts: [
        {
          organization_id: ORG,
          person_id: PERSON,
          kind: "EMAIL",
          is_primary: false,
          created_at: "2026-01-01",
          value_ciphertext: await encryptJson({ value: "antigo@example.test" }, key),
        },
        {
          organization_id: ORG,
          person_id: PERSON,
          kind: "EMAIL",
          is_primary: true,
          created_at: "2025-01-01",
          value_ciphertext: await encryptJson({ value: "titular@example.test" }, key),
        },
      ],
      person_gateway_customers: [],
    };
    const rpcCalls: Array<{ fn: string; args: Record<string, unknown> }> = [];
    const client = familyClient(
      tables,
      {
        reveal_person_cpf_ciphertext: await encryptJson(
          { identifier: "123.456.789-09", identifierType: "CPF" },
          key,
        ),
      },
      rpcCalls,
    );
    const store = supabaseAsaasChargeStore(client, key);

    const context = await store.getReceivableContext({
      organizationId: ORG,
      receivableSource: "UNIVERSAL",
      receivableId: OBLIGATION,
    });
    assertEquals(context.counterpartyId, null);
    assertEquals(context.householdId, "household-1");
    assertEquals(context.payerPersonId, PERSON);
    assertEquals(context.description, "PLAN-1 — Mensalidade 1");

    const payer = await store.getPayerBillingCustomer!(ORG, PERSON);
    assertEquals(payer, {
      personId: PERSON,
      name: "Titular Fictício",
      cpfCnpj: "12345678909",
      email: "titular@example.test",
    });
    assertEquals(rpcCalls, [
      {
        fn: "reveal_person_cpf_ciphertext",
        args: {
          target_organization_id: ORG,
          target_person_id: PERSON,
          purpose: "ASAAS_CUSTOMER",
          request_id: null,
        },
      },
    ]);

    assertEquals(await store.findPayerAsaasCustomer!(ORG, PERSON, "SANDBOX"), null);
    await store.savePayerAsaasCustomer!(ORG, PERSON, "SANDBOX", "cus_1");
    await store.savePayerAsaasCustomer!(ORG, PERSON, "SANDBOX", "cus_2");
    assertEquals(tables.person_gateway_customers.length, 1);
    assertEquals(await store.findPayerAsaasCustomer!(ORG, PERSON, "SANDBOX"), "cus_2");
    assertEquals(await store.findPayerAsaasCustomer!(ORG, PERSON, "PRODUCTION"), null);
    await store.markPayerAsaasCustomerStale!(ORG, PERSON, "SANDBOX", "cus_2");
    assertEquals(tables.person_gateway_customers[0]?.status, "STALE");
    assertEquals(await store.findPayerAsaasCustomer!(ORG, PERSON, "SANDBOX"), null);
  },
);

Deno.test("H19: inactive holder or missing CPF is a business error without details", async () => {
  const key = "test-encryption-key";
  const rpcCalls: Array<{ fn: string; args: Record<string, unknown> }> = [];
  const inactive = familyClient(
    { people: [{ id: PERSON, organization_id: ORG, full_name: "X", status: "INACTIVE" }] },
    {},
    rpcCalls,
  );
  await assertRejects(
    () => supabaseAsaasChargeStore(inactive, key).getPayerBillingCustomer!(ORG, PERSON),
    (error) => error instanceof AsaasRoutingError,
    "inactive",
  );
  const noCpf = familyClient(
    { people: [{ id: PERSON, organization_id: ORG, full_name: "X", status: "ACTIVE" }] },
    {},
    rpcCalls,
  );
  await assertRejects(
    () => supabaseAsaasChargeStore(noCpf, key).getPayerBillingCustomer!(ORG, PERSON),
    (error) => error instanceof AsaasRoutingError && /CPF/.test(String(error.message)),
    "no cpf",
  );
});

Deno.test(
  "H19: universal agreement with counterparty (Flow) does not look up a household",
  async () => {
    const tables: Record<string, Array<Record<string, unknown>>> = {
      receivable_obligations: [
        {
          id: OBLIGATION,
          organization_id: ORG,
          sequence: 2,
          description: "Aluguel",
          billing_agreement_id: "a2",
        },
      ],
      billing_agreements: [
        {
          id: "a2",
          organization_id: ORG,
          number: "ALG-1",
          counterparty_id: COUNTERPARTY,
          household_id: null,
        },
      ],
    };
    const { client } = memoryClient(tables);
    const context = await supabaseAsaasChargeStore(client, "k").getReceivableContext({
      organizationId: ORG,
      receivableSource: "UNIVERSAL",
      receivableId: OBLIGATION,
    });
    assertEquals(context.counterpartyId, COUNTERPARTY);
    assertEquals("payerPersonId" in context, false);
    assertEquals("householdId" in context, false);
  },
);
