import { describe, expect, it } from "vitest";
import { FakePaglogProvider } from "../../supabase/functions/_shared/payments/fake-paglog";
import { PaglogProvider } from "../../supabase/functions/_shared/payments/paglog-provider";
import {
  asaasChargeState,
  asaasPixProvider,
  contractPixProvider,
  parseAsaasPixWebhook,
  type ConsumerPixProvider,
  type PixChargeState,
} from "../../supabase/functions/_shared/pedidos-pix/provider";
import {
  openConsumerPix,
  validConsumerDocument,
} from "../../supabase/functions/pedidos-order-core/pix";
import { createOrderCoreHandler } from "../../supabase/functions/pedidos-order-core/core";
import {
  createPaymentsHandler,
  runPixWorker,
  type PaymentsRpc,
} from "../../supabase/functions/pedidos-payments/core";

const STORE = "11111111-1111-4111-8111-111111111111";
const ACCOUNT = "22222222-2222-4222-8222-222222222222";
const CHARGE = "33333333-3333-4333-8333-333333333333";
const API_KEY = "chave-secreta-da-loja-0123456789";
const TOKEN = "t".repeat(43);
const DISPATCH_TOKEN = "44444444-4444-4444-8444-444444444444";

type Call = { fn: string; args: Record<string, unknown> };

/** Banco de mentira: cada RPC devolve o que o teste mandar e registra a chamada. */
function fakeDb(answers: Record<string, unknown | ((args: Record<string, unknown>) => unknown)>) {
  const calls: Call[] = [];
  const client: PaymentsRpc = {
    rpc: async (fn, args) => {
      calls.push({ fn, args });
      if (!(fn in answers)) return { data: null, error: { message: `unexpected ${fn}` } };
      const answer = answers[fn];
      return {
        data: typeof answer === "function" ? (answer as (a: typeof args) => unknown)(args) : answer,
        error: null,
      };
    },
  };
  return { client, calls };
}

const secret = { gateway: "asaas", environment: "sandbox", accountRef: "acc-a", apiKey: API_KEY };

const context = (accountStatus = "active") => ({
  order_id: "o1",
  restaurant_id: STORE,
  order_number: "0001",
  customer_name: "Cliente",
  order_status: "awaiting_payment",
  amount_cents: 5000,
  environment: "sandbox",
  route_inputs: {
    flagEnabled: true,
    rule: null,
    accounts: [
      {
        id: ACCOUNT,
        empresaId: STORE,
        gateway: "asaas",
        environment: "sandbox",
        status: accountStatus,
        accountRef: "acc-a",
      },
    ],
    enabledProviders: ["asaas"],
    defaultAccountOwnerEmpresaId: null,
  },
});

function fakeProvider(overrides: Partial<ConsumerPixProvider> = {}) {
  const seen: { amount?: bigint; document?: string; refunds: number; cancels: number } = {
    refunds: 0,
    cancels: 0,
  };
  const provider: ConsumerPixProvider = {
    createPix: async (input) => {
      seen.amount = input.amountCents;
      seen.document = input.customer.document;
      return {
        providerChargeId: "pay_1",
        providerCustomerId: "cus_1",
        amountCents: input.amountCents,
        copyPaste: "000201",
        qrImageBase64: "aW1n",
      };
    },
    readCharge: async () => ({ state: "PAID" as PixChargeState, amountCents: 5000n }),
    cancel: async () => {
      seen.cancels += 1;
    },
    refund: async () => {
      seen.refunds += 1;
      return { outcome: "completed", providerRefundId: "ref_1" };
    },
    parseWebhook: ({ rawBody }) => Promise.resolve(parseAsaasPixWebhook(rawBody)),
    ...overrides,
  };
  return { provider, seen };
}

const openArgs = (client: PaymentsRpc, provider: ConsumerPixProvider | null) => ({
  client,
  providers: () => provider,
  token: TOKEN,
  document: "52998224725",
  now: Date.parse("2026-11-08T12:00:00Z"),
  log: () => {},
});

describe("POST /pix", () => {
  const db = () =>
    fakeDb({
      mobipedidos_pix_context: context(),
      mobipedidos_pix_charge_open: {
        charge_id: CHARGE,
        amount_cents: 5000,
        frozen: false,
        dispatching: false,
        dispatch_token: DISPATCH_TOKEN,
        external_reference: `mobipedidos:${STORE}:${CHARGE}`,
      },
      mobipedidos_pix_charge_secret: secret,
      mobipedidos_pix_charge_record: { charge_id: CHARGE, status: "pending" },
      mobipedidos_pix_charge_dispatch_release: null,
      mobipedidos_pix_status: { order_status: "awaiting_payment" },
    });

  it("cobra o valor do banco, grava a rota antes do gateway e devolve só o status", async () => {
    const { client, calls } = db();
    const { provider, seen } = fakeProvider();
    const result = await openConsumerPix(openArgs(client, provider));
    expect(seen.amount).toBe(5000n);
    const names = calls.map((call) => call.fn);
    expect(names.indexOf("mobipedidos_pix_charge_open")).toBeLessThan(
      names.indexOf("mobipedidos_pix_charge_record"),
    );
    const route = calls.find((call) => call.fn === "mobipedidos_pix_charge_open")!.args
      .p_route as Record<string, unknown>;
    expect(route).toMatchObject({
      kind: "billing_account",
      billingAccountId: ACCOUNT,
      receiverEmpresaId: STORE,
      gateway: "asaas",
    });
    expect(JSON.stringify(result)).not.toContain(API_KEY);
  });

  it("nunca grava nem repassa ao banco o CPF nem a chave", async () => {
    const { client, calls } = db();
    await openConsumerPix(openArgs(client, fakeProvider().provider));
    const sent = JSON.stringify(calls.map((call) => call.args));
    expect(sent).not.toContain("52998224725");
    expect(sent).not.toContain(API_KEY);
  });

  it("sem conta ativa da loja recusa e não abre cobrança", async () => {
    const { client, calls } = fakeDb({ mobipedidos_pix_context: context("suspended") });
    await expect(openConsumerPix(openArgs(client, fakeProvider().provider))).rejects.toThrow(
      "MP-PAY-422-PIX_UNAVAILABLE",
    );
    expect(calls.map((call) => call.fn)).toEqual(["mobipedidos_pix_context"]);
  });

  it("cobrança já despachada não chama o gateway de novo", async () => {
    const { client } = fakeDb({
      mobipedidos_pix_context: context(),
      mobipedidos_pix_charge_open: { charge_id: CHARGE, amount_cents: 5000, frozen: true },
      mobipedidos_pix_status: { order_status: "awaiting_payment" },
    });
    const { provider, seen } = fakeProvider();
    await openConsumerPix(openArgs(client, provider));
    expect(seen.amount).toBeUndefined();
  });

  it("falha do gateway vira código e o pedido fica intacto", async () => {
    const { client, calls } = db();
    const { provider } = fakeProvider({
      createPix: () => Promise.reject(new Error(`boom ${API_KEY}`)),
    });
    await expect(openConsumerPix(openArgs(client, provider))).rejects.toThrow("MP-PAY-502-GATEWAY");
    expect(calls.some((call) => call.fn === "mobipedidos_pix_charge_record")).toBe(false);
    // Devolve a concessão para o consumidor tentar de novo sem esperar.
    expect(
      calls.find((call) => call.fn === "mobipedidos_pix_charge_dispatch_release")?.args,
    ).toEqual({ p_charge_id: CHARGE, p_dispatch_token: DISPATCH_TOKEN });
  });

  it("outra chamada em despacho: não chama o gateway e devolve o status", async () => {
    const { client, calls } = fakeDb({
      mobipedidos_pix_context: context(),
      mobipedidos_pix_charge_open: {
        charge_id: CHARGE,
        amount_cents: 5000,
        frozen: false,
        dispatching: true,
      },
      mobipedidos_pix_status: { order_status: "awaiting_payment" },
    });
    const { provider, seen } = fakeProvider();
    expect(await openConsumerPix(openArgs(client, provider))).toEqual({
      order_status: "awaiting_payment",
    });
    expect(seen.amount).toBeUndefined();
    expect(calls.some((call) => call.fn === "mobipedidos_pix_charge_secret")).toBe(false);
  });

  it("409 ao gravar: cancela a órfã e devolve o status", async () => {
    const { client: base } = fakeDb({
      mobipedidos_pix_context: context(),
      mobipedidos_pix_charge_open: {
        charge_id: CHARGE,
        amount_cents: 5000,
        frozen: false,
        dispatching: false,
        dispatch_token: DISPATCH_TOKEN,
        external_reference: "ref",
      },
      mobipedidos_pix_charge_secret: secret,
      mobipedidos_pix_status: { order_status: "awaiting_payment" },
    });
    const client: PaymentsRpc = {
      rpc: (fn, args) =>
        fn === "mobipedidos_pix_charge_record"
          ? Promise.resolve({ data: null, error: { message: "MP-PAY-409-CHARGE" } })
          : base.rpc(fn, args),
    };
    const cancelled: string[] = [];
    const { provider } = fakeProvider({
      cancel: async (id) => {
        cancelled.push(id);
      },
    });
    expect(await openConsumerPix(openArgs(client, provider))).toEqual({
      order_status: "awaiting_payment",
    });
    expect(cancelled).toEqual(["pay_1"]);
  });

  it("outro erro ao gravar não cancela nada no gateway", async () => {
    const { client: base } = fakeDb({
      mobipedidos_pix_context: context(),
      mobipedidos_pix_charge_open: {
        charge_id: CHARGE,
        amount_cents: 5000,
        frozen: false,
        external_reference: "ref",
      },
      mobipedidos_pix_charge_secret: secret,
    });
    const client: PaymentsRpc = {
      rpc: (fn, args) =>
        fn === "mobipedidos_pix_charge_record"
          ? Promise.resolve({ data: null, error: { message: "MP-PAY-409-AMOUNT" } })
          : base.rpc(fn, args),
    };
    const { provider, seen } = fakeProvider();
    await expect(openConsumerPix(openArgs(client, provider))).rejects.toThrow("MP-PAY-409-AMOUNT");
    expect(seen.cancels).toBe(0);
  });

  it("confere o CPF", () => {
    expect(validConsumerDocument("52998224725")).toBe(true);
    expect(validConsumerDocument("52998224724")).toBe(false);
    expect(validConsumerDocument("11111111111")).toBe(false);
    expect(validConsumerDocument("abc")).toBe(false);
  });
});

const webhookRequest = (
  headers: Record<string, string>,
  body: string,
  query = `?conta=${ACCOUNT}`,
) =>
  new Request(`https://unit.invalid/pedidos-payments/webhook${query}`, {
    method: "POST",
    headers,
    body,
  });

const asaasBody = (event = "PAYMENT_RECEIVED") =>
  JSON.stringify({ id: "evt_1", event, payment: { id: "pay_1", value: 1, status: "RECEIVED" } });

const handlerDeps = (client: PaymentsRpc, provider: ConsumerPixProvider) => ({
  client: () => client,
  providers: () => provider,
  workerSecret: "w".repeat(32),
});

describe("webhook", () => {
  const accepted = () =>
    fakeDb({
      mobipedidos_payment_webhook_account: { accepted: true },
      mobipedidos_payment_account_secret: secret,
      mobipedidos_payment_event_apply: { duplicate: false, outcome: "released" },
    });
  const headers = { "asaas-access-token": "token-webhook-loja-0123456789" };

  it("segue ativo sem depender da env: Pix pago com cobrança aberta libera o pedido", async () => {
    const { client, calls } = accepted();
    const handler = createPaymentsHandler({
      ...handlerDeps(client, fakeProvider().provider),
      enabled: false,
    } as Parameters<typeof createPaymentsHandler>[0]);
    expect((await handler(webhookRequest(headers, asaasBody()))).status).toBe(200);
    expect(calls.some((call) => call.fn === "mobipedidos_payment_event_apply")).toBe(true);
  });

  it("assinatura errada responde 401 e nada é aplicado", async () => {
    const { client, calls } = fakeDb({
      mobipedidos_payment_webhook_account: { accepted: false, reason: "unauthorized" },
    });
    const handler = createPaymentsHandler(handlerDeps(client, fakeProvider().provider));
    const response = await handler(webhookRequest(headers, asaasBody()));
    expect(response.status).toBe(401);
    expect(calls.map((call) => call.fn)).toEqual(["mobipedidos_payment_webhook_account"]);
  });

  it("confere o token pelo sha256, sem mandar o token ao banco", async () => {
    const { client, calls } = accepted();
    const handler = createPaymentsHandler(handlerDeps(client, fakeProvider().provider));
    await handler(webhookRequest(headers, asaasBody()));
    const args = calls[0]!.args;
    expect(args.p_token_sha256).toMatch(/^[0-9a-f]{64}$/);
    expect(JSON.stringify(calls)).not.toContain("token-webhook-loja");
  });

  it("valor aplicado vem da API, não do corpo do webhook", async () => {
    const { client, calls } = accepted();
    const handler = createPaymentsHandler(handlerDeps(client, fakeProvider().provider));
    expect((await handler(webhookRequest(headers, asaasBody()))).status).toBe(200);
    const event = calls.find((call) => call.fn === "mobipedidos_payment_event_apply")!.args
      .p_event as Record<string, unknown>;
    expect(event).toMatchObject({ event_type: "PAYMENT_CONFIRMED", amount_cents: "5000" });
  });

  it("webhook que diz pago sem a API confirmar não libera", async () => {
    const { client, calls } = accepted();
    const { provider } = fakeProvider({
      readCharge: async () => ({ state: "PENDING", amountCents: 5000n }),
    });
    await createPaymentsHandler(handlerDeps(client, provider))(
      webhookRequest(headers, asaasBody()),
    );
    const event = calls.find((call) => call.fn === "mobipedidos_payment_event_apply")!.args
      .p_event as Record<string, unknown>;
    expect(event.event_type).toBe("OBSERVE");
  });

  it("API fora do ar responde 503 para o gateway repetir, sem gravar o evento", async () => {
    const { client, calls } = accepted();
    const { provider } = fakeProvider({ readCharge: () => Promise.reject(new Error("down")) });
    const response = await createPaymentsHandler(handlerDeps(client, provider))(
      webhookRequest(headers, asaasBody()),
    );
    expect(response.status).toBe(503);
    expect(calls.some((call) => call.fn === "mobipedidos_payment_event_apply")).toBe(false);
  });

  it("repetido responde 200 com duplicate", async () => {
    const { client } = fakeDb({
      mobipedidos_payment_webhook_account: { accepted: true },
      mobipedidos_payment_account_secret: secret,
      mobipedidos_payment_event_apply: { duplicate: true },
    });
    const response = await createPaymentsHandler(handlerDeps(client, fakeProvider().provider))(
      webhookRequest(headers, asaasBody()),
    );
    expect(await response.json()).toEqual({ received: true, duplicate: true });
  });

  it("conta inválida responde 404 e corpo inválido 400", async () => {
    const { client } = accepted();
    const handler = createPaymentsHandler(handlerDeps(client, fakeProvider().provider));
    expect((await handler(webhookRequest(headers, asaasBody(), "?conta=x"))).status).toBe(404);
    expect((await handler(webhookRequest(headers, "{"))).status).toBe(400);
  });

  it("mapeia os eventos do Asaas", () => {
    const type = (event: string) =>
      parseAsaasPixWebhook(new TextEncoder().encode(asaasBody(event)))?.type;
    expect(type("PAYMENT_CONFIRMED")).toBe("PAYMENT_CONFIRMED");
    expect(type("PAYMENT_REFUNDED")).toBe("REFUND_CONFIRMED");
    expect(type("PAYMENT_REFUND_DENIED")).toBe("REFUND_DENIED");
    expect(type("PAYMENT_CHARGEBACK_REQUESTED")).toBe("CHARGEBACK");
    expect(type("PAYMENT_AWAITING_CHARGEBACK_REVERSAL")).toBe("CHARGEBACK_REVERSED");
    expect(type("PAYMENT_DELETED")).toBe("CHARGE_CANCELLED");
    expect(type("PAYMENT_UPDATED")).toBe("OBSERVE");
    expect(asaasChargeState({ status: "RECEIVED", deleted: false })).toBe("PAID");
    expect(asaasChargeState({ status: "RECEIVED", deleted: true })).toBe("CANCELLED");
  });
});

describe("worker", () => {
  const queue = (overrides: Record<string, unknown> = {}) => ({
    cancels: [],
    reconcile: [],
    refunds: [],
    ...overrides,
  });
  const refund = {
    refund_id: "r1",
    charge_id: CHARGE,
    amount_cents: 5000,
    attempts: 1,
    provider_charge_id: "pay_1",
    account_id: ACCOUNT,
  };

  it("sem o segredo interno responde 404", async () => {
    const { client, calls } = fakeDb({});
    const response = await createPaymentsHandler(handlerDeps(client, fakeProvider().provider))(
      new Request("https://unit.invalid/pedidos-payments/worker", {
        method: "POST",
        headers: { "x-eva-internal-secret": "errado" },
      }),
    );
    expect(response.status).toBe(404);
    expect(calls).toHaveLength(0);
  });

  it("estorna e registra", async () => {
    const { client, calls } = fakeDb({
      mobipedidos_pix_expire_due: { expired: 0 },
      mobipedidos_pix_worker_queue: queue({ refunds: [refund] }),
      mobipedidos_payment_account_secret: secret,
      mobipedidos_pix_refund_record: { status: "succeeded" },
    });
    const { provider, seen } = fakeProvider();
    const receipt = await runPixWorker(client, () => provider);
    expect(seen.refunds).toBe(1);
    expect(receipt.refunded).toBe(1);
    expect(calls.find((call) => call.fn === "mobipedidos_pix_refund_record")!.args.p_outcome).toBe(
      "completed",
    );
  });

  it("nova tentativa olha o gateway antes: não estorna duas vezes", async () => {
    const { client, calls } = fakeDb({
      mobipedidos_pix_expire_due: { expired: 0 },
      mobipedidos_pix_worker_queue: queue({ refunds: [{ ...refund, attempts: 2 }] }),
      mobipedidos_payment_account_secret: secret,
      mobipedidos_pix_refund_record: { status: "succeeded" },
    });
    const { provider, seen } = fakeProvider({
      readCharge: async () => ({ state: "REFUNDED", amountCents: 5000n }),
    });
    await runPixWorker(client, () => provider);
    expect(seen.refunds).toBe(0);
    expect(calls.find((call) => call.fn === "mobipedidos_pix_refund_record")!.args.p_outcome).toBe(
      "completed",
    );
  });

  it("primeira tentativa também olha o gateway: estorno em andamento não recebe POST", async () => {
    for (const attempts of [1, 2]) {
      const { client, calls } = fakeDb({
        mobipedidos_pix_expire_due: { expired: 0 },
        mobipedidos_pix_worker_queue: queue({ refunds: [{ ...refund, attempts }] }),
        mobipedidos_payment_account_secret: secret,
        mobipedidos_pix_refund_record: { status: "processing" },
      });
      const { provider, seen } = fakeProvider({
        readCharge: async () => ({ state: "REFUNDING", amountCents: 5000n }),
      });
      await runPixWorker(client, () => provider);
      expect(seen.refunds).toBe(0);
      expect(
        calls.find((call) => call.fn === "mobipedidos_pix_refund_record")!.args.p_outcome,
      ).toBe("pending");
    }
  });

  it("só estorna com a cobrança paga: contestação não recebe POST e registra a falha", async () => {
    for (const state of ["CHARGEBACK", "CANCELLED", "PENDING", "OTHER"] as PixChargeState[]) {
      const { client, calls } = fakeDb({
        mobipedidos_pix_expire_due: { expired: 0 },
        mobipedidos_pix_worker_queue: queue({ refunds: [refund] }),
        mobipedidos_payment_account_secret: secret,
        mobipedidos_pix_refund_record: { status: "failed" },
      });
      const { provider, seen } = fakeProvider({
        readCharge: async () => ({ state, amountCents: 5000n }),
      });
      const receipt = await runPixWorker(client, () => provider);
      expect(seen.refunds).toBe(0);
      expect(receipt.failures).toBe(1);
      expect(calls.find((call) => call.fn === "mobipedidos_pix_refund_record")!.args).toMatchObject(
        { p_outcome: "failed", p_error_code: `refund_blocked_${state.toLowerCase()}` },
      );
    }
  });

  it("conta sem chave ou provedor registra a falha: estorno não fica preso em processing", async () => {
    const down = fakeDb({
      mobipedidos_pix_expire_due: { expired: 0 },
      mobipedidos_pix_worker_queue: queue({ refunds: [refund] }),
      mobipedidos_pix_refund_record: { status: "failed" },
    });
    await runPixWorker(down.client, () => fakeProvider().provider);
    expect(
      down.calls.find((call) => call.fn === "mobipedidos_pix_refund_record")!.args,
    ).toMatchObject({ p_outcome: "failed", p_error_code: "gateway_error" });

    const closed = fakeDb({
      mobipedidos_pix_expire_due: { expired: 0 },
      mobipedidos_pix_worker_queue: queue({ refunds: [refund] }),
      mobipedidos_payment_account_secret: secret,
      mobipedidos_pix_refund_record: { status: "failed" },
    });
    await runPixWorker(closed.client, () => null);
    expect(
      closed.calls.find((call) => call.fn === "mobipedidos_pix_refund_record")!.args,
    ).toMatchObject({ p_outcome: "failed", p_error_code: "provider_unavailable" });
  });

  it("gateway recusando registra a falha com código, sem texto do erro", async () => {
    const { client, calls } = fakeDb({
      mobipedidos_pix_expire_due: { expired: 0 },
      mobipedidos_pix_worker_queue: queue({ refunds: [refund] }),
      mobipedidos_payment_account_secret: secret,
      mobipedidos_pix_refund_record: { status: "failed" },
    });
    const { provider } = fakeProvider({
      refund: () =>
        Promise.reject(Object.assign(new Error(API_KEY), { code: "asaas_unavailable" })),
    });
    const receipt = await runPixWorker(client, () => provider);
    expect(receipt.failures).toBe(1);
    const args = calls.find((call) => call.fn === "mobipedidos_pix_refund_record")!.args;
    expect(args).toMatchObject({ p_outcome: "failed", p_error_code: "asaas_unavailable" });
  });

  it("conciliação aplica o que o webhook perdeu, com id estável", async () => {
    const { client, calls } = fakeDb({
      mobipedidos_pix_expire_due: { expired: 1 },
      mobipedidos_pix_worker_queue: queue({
        reconcile: [
          {
            charge_id: CHARGE,
            provider_charge_id: "pay_1",
            account_id: ACCOUNT,
            amount_cents: 5000,
          },
        ],
      }),
      mobipedidos_payment_account_secret: secret,
      mobipedidos_payment_event_apply: { duplicate: false, outcome: "released" },
    });
    await runPixWorker(client, () => fakeProvider().provider);
    const event = calls.find((call) => call.fn === "mobipedidos_payment_event_apply")!.args
      .p_event as Record<string, unknown>;
    expect(event).toMatchObject({
      provider_event_id: `reconcile:${CHARGE}:PAID`,
      event_type: "PAYMENT_CONFIRMED",
      amount_cents: "5000",
    });
  });

  it("uma cobrança com erro não para as outras", async () => {
    const { client } = fakeDb({
      mobipedidos_pix_expire_due: { expired: 0 },
      mobipedidos_pix_worker_queue: queue({
        cancels: [
          { charge_id: "c1", provider_charge_id: "pay_1", account_id: ACCOUNT },
          { charge_id: "c2", provider_charge_id: "pay_2", account_id: ACCOUNT },
        ],
      }),
      mobipedidos_payment_account_secret: secret,
      mobipedidos_pix_charge_gateway_cancelled: null,
    });
    let count = 0;
    const { provider } = fakeProvider({
      cancel: async () => {
        count += 1;
        if (count === 1) throw new Error("down");
      },
    });
    const receipt = await runPixWorker(client, () => provider);
    expect(receipt).toMatchObject({ cancelled: 1, failures: 1 });
  });
});

describe("EVA_MOBIPEDIDOS_PIX_ENABLED desligada no Order Core", () => {
  const handler = (rpc: PaymentsRpc["rpc"]) =>
    createOrderCoreHandler({
      enabled: true,
      pixEnabled: false,
      client: () => ({ rpc }),
      allowedOrigins: [],
      checkoutLimiter: async () => ({ allowed: true, retryAfterSeconds: 0 }),
      readLimiter: async () => ({ allowed: true, retryAfterSeconds: 0 }),
    } as unknown as Parameters<typeof createOrderCoreHandler>[0]);
  const checkout = (paymentMethod: string) =>
    new Request("https://unit.invalid/pedidos-order-core/checkout", {
      method: "POST",
      body: JSON.stringify({
        slug: "loja",
        idempotency_key: "k".repeat(20),
        payload: { payment_method: paymentMethod },
      }),
    });

  it("checkout online recusa antes do banco", async () => {
    const { client, calls } = fakeDb({});
    const response = await handler(client.rpc)(checkout("online"));
    expect(response.status).toBe(503);
    expect((await response.json()).code).toBe("MP-PAY-503-DISABLED");
    expect(calls).toHaveLength(0);
  });

  it("checkout em dinheiro segue", async () => {
    const { client, calls } = fakeDb({
      mobipedidos_create_order: { order_id: "o1", order_number: "0001" },
    });
    expect((await handler(client.rpc)(checkout("cash"))).status).toBe(201);
    expect(calls).toHaveLength(1);
  });

  it("quem já tem cobrança aberta continua vendo a situação", async () => {
    const { client } = fakeDb({ mobipedidos_pix_status: { order_status: "awaiting_payment" } });
    const response = await handler(client.rpc)(
      new Request(`https://unit.invalid/pedidos-order-core/pix-status?token=${TOKEN}`),
    );
    expect(response.status).toBe(200);
  });
});

describe("Asaas", () => {
  const respond = (body: unknown, status = 200) =>
    new Response(JSON.stringify(body), { status, headers: { "content-type": "application/json" } });
  const payment = (overrides: Record<string, unknown> = {}) => ({
    id: "pay_1",
    customer: "cus_1",
    status: "PENDING",
    billingType: "PIX",
    value: 50,
    dueDate: "2026-11-09",
    ...overrides,
  });

  it("estorno vai para a rota certa, em reais, com a chave só no header", async () => {
    const seen: { url: string; body?: string; key?: string }[] = [];
    const fetcher = (async (url: string, init: RequestInit) => {
      seen.push({
        url: String(url),
        body: init.body as string,
        key: (init.headers as Record<string, string>).access_token,
      });
      return respond(payment({ status: "REFUNDED" }));
    }) as unknown as typeof fetch;
    const result = await asaasPixProvider(API_KEY, "sandbox", fetcher).refund({
      providerChargeId: "pay_1",
      amountCents: 5000n,
      idempotencyKey: "k",
    });
    expect(result.outcome).toBe("completed");
    expect(seen[0]!.url).toContain("api-sandbox.asaas.com/v3/payments/pay_1/refund");
    expect(JSON.parse(seen[0]!.body!).value).toBe(50);
    expect(seen[0]!.key).toBe(API_KEY);
    expect(seen[0]!.body).not.toContain(API_KEY);
  });

  it("estorno pedido ou em andamento tem estado próprio", () => {
    expect(asaasChargeState({ status: "REFUND_REQUESTED" })).toBe("REFUNDING");
    expect(asaasChargeState({ status: "REFUND_IN_PROGRESS" })).toBe("REFUNDING");
  });

  it("estorno ainda em andamento fica pendente", async () => {
    const fetcher = (async () =>
      respond(payment({ status: "REFUND_IN_PROGRESS" }))) as unknown as typeof fetch;
    const result = await asaasPixProvider(API_KEY, "sandbox", fetcher).refund({
      providerChargeId: "pay_1",
      amountCents: 5000n,
      idempotencyKey: "k",
    });
    expect(result.outcome).toBe("pending");
  });

  it("erro do Asaas não carrega a chave", async () => {
    const fetcher = (async () =>
      respond({ errors: [{ code: "x", description: API_KEY }] }, 400)) as unknown as typeof fetch;
    const error = await asaasPixProvider(API_KEY, "sandbox", fetcher)
      .readCharge("pay_1")
      .catch((caught: unknown) => caught as Error);
    expect(JSON.stringify(error)).not.toContain(API_KEY);
    expect((error as Error).message).not.toContain(API_KEY);
  });
});

describe("Paglog por contrato", () => {
  const input = {
    idempotencyKey: CHARGE,
    externalReference: "ref",
    amountCents: 5000n,
    dueDate: "2026-11-09",
    description: "Pedido",
    customer: { name: "Cliente", document: "52998224725" },
    accountRef: "acc-paglog",
  };

  it("o adapter real segue bloqueado até o sandbox", async () => {
    await expect(contractPixProvider(new PaglogProvider()).createPix(input)).rejects.toThrow(
      "bloqueado",
    );
  });

  it("o fake passa pelo fluxo completo: gera, confirma, estorna", async () => {
    const fake = new FakePaglogProvider();
    const provider = contractPixProvider(fake);
    const created = await provider.createPix(input);
    expect(created.copyPaste).toContain("000201");
    expect(await provider.createPix(input)).toMatchObject({
      providerChargeId: created.providerChargeId,
    });
    fake.markPaid(created.providerChargeId);
    expect((await provider.readCharge(created.providerChargeId)).state).toBe("PAID");
    const refund = await provider.refund({
      providerChargeId: created.providerChargeId,
      amountCents: 5000n,
      idempotencyKey: "r",
    });
    expect(refund.outcome).toBe("completed");
    expect((await provider.readCharge(created.providerChargeId)).state).toBe("REFUNDED");
  });

  it("assinatura errada do fake é recusada no webhook", async () => {
    const fake = new FakePaglogProvider();
    const provider = contractPixProvider(fake);
    const { body, signature } = await fake.signWebhook({
      id: "evt",
      type: "PAYMENT_CONFIRMED",
      occurredAt: "2026-11-08T12:00:00Z",
      chargeId: "c",
    });
    await expect(
      provider.parseWebhook({
        headers: { "x-fake-paglog-signature": "f".repeat(64) },
        rawBody: body,
      }),
    ).rejects.toThrow();
    expect(
      await provider.parseWebhook({
        headers: { "x-fake-paglog-signature": signature },
        rawBody: body,
      }),
    ).toMatchObject({ type: "PAYMENT_CONFIRMED", providerChargeId: "c" });
  });
});
