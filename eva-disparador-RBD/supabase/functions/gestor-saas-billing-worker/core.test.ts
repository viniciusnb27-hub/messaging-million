import { AsaasError, type AsaasCreatePaymentInput } from "../_shared/gestor/asaas-client.ts";
import {
  parseSaasBillingRequest,
  runSaasBilling,
  type SaasBillingDeps,
  type SaasBillingRuntime,
  type SaasInvoiceToEmit,
} from "./core.ts";

function assertEquals<T>(actual: T, expected: T): void {
  const replacer = (_: string, value: unknown) =>
    typeof value === "bigint" ? value.toString() : value;
  if (JSON.stringify(actual, replacer) !== JSON.stringify(expected, replacer)) {
    throw new Error(
      `expected ${JSON.stringify(expected, replacer)}, received ${JSON.stringify(actual, replacer)}`,
    );
  }
}

const ACCOUNT = "22222222-2222-4222-8222-222222222222";
const INVOICE: SaasInvoiceToEmit = {
  invoiceId: "33333333-3333-4333-8333-333333333333",
  tenantId: "44444444-4444-4444-8444-444444444444",
  number: "GF-202610-444444444444",
  competence: "2026-10",
  dueDate: "2026-11-10",
  totalCents: 12345,
  billingAccountId: ACCOUNT,
  payer: {
    legalName: "Empresa Fictícia Ltda",
    legalDocument: "00000000000191",
    billingEmail: null,
    asaasCustomerId: null,
  },
};

function setup(
  runtime: Partial<SaasBillingRuntime> = {},
  invoices: SaasInvoiceToEmit[] = [INVOICE],
) {
  const calls: string[] = [];
  const payments: AsaasCreatePaymentInput[] = [];
  const records: unknown[] = [];
  const releases: string[] = [];
  const batches = [invoices];
  const deps: SaasBillingDeps = {
    runtime: () =>
      Promise.resolve({
        enabled: true,
        jobEnabled: true,
        billingAccountId: ACCOUNT,
        billingEnvironment: "sandbox",
        billingType: "BOLETO",
        previousCompetence: "2026-10",
        ...runtime,
      }),
    generateDue: (competence) => {
      calls.push(`generate:${competence}`);
      return Promise.resolve({ status: "DONE" });
    },
    invoicesToEmit: () => Promise.resolve(batches.shift() ?? []),
    platformCredentials: (id, env) => {
      calls.push(`credentials:${id}:${env}`);
      return Promise.resolve({
        apiKey: "chave-ficticia-da-yatta-0000000000",
        environment: "SANDBOX",
      });
    },
    asaas: () => ({
      findOrCreateCustomer: (input) => {
        calls.push(`customer:${input.externalReference}:${input.enableNotifications}`);
        return Promise.resolve({ id: "cus_1" });
      },
      createPayment: (input) => {
        payments.push(input);
        return Promise.resolve({ id: "pay_1", invoiceUrl: "https://asaas.test/i/pay_1" });
      },
    }),
    recordEmission: (input) => {
      records.push(input);
      return Promise.resolve();
    },
    releaseInvoice: (invoiceId, errorCode) => {
      releases.push(`${invoiceId}:${errorCode}`);
      return Promise.resolve();
    },
  };
  return { deps, calls, payments, records, releases, batches };
}

Deno.test("flag desligada não gera nem emite", async () => {
  const { deps, calls } = setup({ enabled: false });
  assertEquals(await runSaasBilling(deps, { mode: "manual", competence: null, emit: true }), {
    status: "DISABLED",
  });
  assertEquals(calls, []);
});

Deno.test("agendador com job desligado não faz nada", async () => {
  const { deps, calls } = setup({ jobEnabled: false });
  const summary = await runSaasBilling(deps, { mode: "scheduled", competence: null, emit: true });
  assertEquals(summary.status, "JOB_DISABLED");
  assertEquals(calls, []);
});

Deno.test("emite pela conta da Yatta com referência idempotente", async () => {
  const { deps, calls, payments, records } = setup();
  const summary = await runSaasBilling(deps, { mode: "manual", competence: "2026-09", emit: true });
  assertEquals(calls, [
    "generate:2026-09",
    `credentials:${ACCOUNT}:sandbox`,
    `customer:gf-tenant:${INVOICE.tenantId}:true`,
  ]);
  assertEquals(payments[0]?.externalReference, `gf-saas:${INVOICE.invoiceId}`);
  assertEquals(payments[0]?.idempotencyKey, `gf-saas:${INVOICE.invoiceId}`);
  assertEquals(payments[0]?.valueCents, 12345n);
  assertEquals(records, [
    {
      invoiceId: INVOICE.invoiceId,
      status: "EMITTED",
      externalId: "pay_1",
      asaasCustomerId: "cus_1",
      paymentUrl: "https://asaas.test/i/pay_1",
    },
  ]);
  assertEquals(summary.emission, {
    skipped: null,
    emitted: 1,
    failed: 0,
    withoutBillingProfile: 0,
  });
});

Deno.test("sem conta da Yatta: gera, mas não emite", async () => {
  const { deps, calls } = setup({ billingAccountId: null });
  const summary = await runSaasBilling(deps, { mode: "manual", competence: null, emit: true });
  assertEquals(calls, ["generate:2026-10"]);
  assertEquals(summary.emission?.skipped, "billing_account_missing");
});

Deno.test("sem perfil de cobrança a fatura espera, sem contar tentativa", async () => {
  const { deps, records, releases } = setup({}, [{ ...INVOICE, payer: null }]);
  const summary = await runSaasBilling(deps, { mode: "manual", competence: null, emit: true });
  assertEquals(records, []);
  assertEquals(releases, [`${INVOICE.invoiceId}:billing_profile_missing`]);
  assertEquals(summary.emission?.withoutBillingProfile, 1);
});

Deno.test("erro do Asaas vira FAILED com código, sem derrubar o lote", async () => {
  const { deps, records } = setup();
  deps.asaas = () => ({
    findOrCreateCustomer: () => Promise.resolve({ id: "cus_1" }),
    createPayment: () => Promise.reject(new AsaasError("asaas_unavailable", "fora", 503, true)),
  });
  const summary = await runSaasBilling(deps, { mode: "manual", competence: null, emit: true });
  assertEquals(records, [
    {
      invoiceId: INVOICE.invoiceId,
      status: "FAILED",
      errorCode: "asaas_unavailable",
      asaasCustomerId: "cus_1",
    },
  ]);
  assertEquals(summary.emission?.failed, 1);
});

Deno.test("cliente já cadastrado usa o link do boleto quando não há invoiceUrl", async () => {
  const { deps, records, calls } = setup({}, [
    { ...INVOICE, payer: { ...INVOICE.payer!, asaasCustomerId: "cus_0" } },
  ]);
  deps.asaas = () => ({
    findOrCreateCustomer: () => Promise.reject(new Error("não deveria buscar")),
    createPayment: () =>
      Promise.resolve({ id: "pay_2", invoiceUrl: null, bankSlipUrl: "https://asaas.test/b/2" }),
  });
  await runSaasBilling(deps, { mode: "manual", competence: null, emit: true });
  assertEquals(calls, ["generate:2026-10", `credentials:${ACCOUNT}:sandbox`]);
  assertEquals(records, [
    {
      invoiceId: INVOICE.invoiceId,
      status: "EMITTED",
      externalId: "pay_2",
      asaasCustomerId: "cus_0",
      paymentUrl: "https://asaas.test/b/2",
    },
  ]);
});

Deno.test("consome a fila em lotes até esvaziar, sem repetir fatura tratada", async () => {
  const second = { ...INVOICE, invoiceId: "55555555-5555-4555-8555-555555555555" };
  const { deps, batches, payments } = setup();
  batches.push([second]);
  const seen: string[][] = [];
  const next = deps.invoicesToEmit;
  deps.invoicesToEmit = (limit, excludeIds) => {
    seen.push([...excludeIds]);
    return next(limit, excludeIds);
  };
  const summary = await runSaasBilling(deps, { mode: "manual", competence: null, emit: true });
  assertEquals(payments.length, 2);
  assertEquals(summary.emission?.emitted, 2);
  assertEquals(seen, [[], [INVOICE.invoiceId], [INVOICE.invoiceId, second.invoiceId]]);
});

Deno.test("erro inesperado devolve a PENDING e segue o lote", async () => {
  const second = { ...INVOICE, invoiceId: "55555555-5555-4555-8555-555555555555" };
  const { deps, records, releases } = setup({}, [INVOICE, second]);
  let calls = 0;
  deps.asaas = () => ({
    findOrCreateCustomer: () => Promise.resolve({ id: "cus_1" }),
    createPayment: () => {
      calls += 1;
      return calls === 1
        ? Promise.reject(new TypeError("rede caiu"))
        : Promise.resolve({ id: "pay_3" });
    },
  });
  const summary = await runSaasBilling(deps, { mode: "manual", competence: null, emit: true });
  assertEquals(releases, [`${INVOICE.invoiceId}:emission_interrupted`]);
  assertEquals(records.length, 1);
  assertEquals(summary.emission?.failed, 1);
  assertEquals(summary.emission?.emitted, 1);
});

Deno.test("falha ao gravar a emissão devolve a fatura à fila", async () => {
  const { deps, releases } = setup();
  deps.recordEmission = () => Promise.reject(new Error("banco fora"));
  const summary = await runSaasBilling(deps, { mode: "manual", competence: null, emit: true });
  assertEquals(releases, [`${INVOICE.invoiceId}:emission_interrupted`]);
  assertEquals(summary.emission?.failed, 1);
});

Deno.test("competência do mês em aberto é recusada antes de gerar", async () => {
  const { deps, calls } = setup();
  const summary = await runSaasBilling(deps, { mode: "manual", competence: "2026-11", emit: true });
  assertEquals(summary, { status: "COMPETENCE_OPEN", competence: "2026-11" });
  assertEquals(calls, []);
});

Deno.test("pedido valida competência", () => {
  assertEquals(parseSaasBillingRequest({ competence: "2026-13" }), null);
  assertEquals(parseSaasBillingRequest({ mode: "x" }), null);
  assertEquals(parseSaasBillingRequest(null), { mode: "scheduled", competence: null, emit: true });
});
