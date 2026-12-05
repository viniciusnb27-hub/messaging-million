import { describe, expect, it, vi } from "vitest";
import {
  type ChargeRoute,
  parseChargeRouteSnapshot,
  resolveChargeRoute,
} from "../../supabase/functions/_shared/payments/charge-routing.ts";
import {
  type GatewayChargeFinish,
  type GatewayChargeReservation,
  type GatewayChargeStore,
  issueGatewayCharge,
} from "../../supabase/functions/_shared/payments/gateway-charge-issue.ts";
import {
  type ChargeSyncCanonicalEvent,
  chargeSyncProviders,
  type ChargeSyncDelivery,
  type ChargeSyncItem,
  type ChargeSyncStore,
  runGatewayChargeSync,
  syncGatewayCharges,
} from "../../supabase/functions/_shared/payments/gateway-charge-sync.ts";
import {
  type PaglogConnectionOpener,
  GATEWAY_CONNECTIONS,
  openPaglogProvider,
} from "../../supabase/functions/_shared/payments/gateway-connections.ts";
import {
  type ClaimedGatewayEvent,
  type GatewayEventFinish,
  processGatewayEvents,
} from "../../supabase/functions/_shared/payments/gateway-event-processor.ts";
import { paymentProviderFor } from "../../supabase/functions/_shared/payments/gateway-routing.ts";
import { paglogEventAdapter } from "../../supabase/functions/_shared/payments/paglog-webhook.ts";
import {
  type ChargeProviderRegistry,
  CHARGE_PROVIDERS,
  createTaxIdVault,
  openSubscriptionChargeProvider,
  paglogChargeOpener,
  type SubscriptionChargeProvider,
} from "../../supabase/functions/_shared/payments/subscription-charge-provider.ts";
import {
  type ProductCheckoutDependencies,
  ProductCheckoutError,
  runProductCheckout,
} from "../../supabase/functions/_shared/product-subscription-checkout.ts";
import {
  envelope,
  OWN_WALLET,
  paglogFakeApi,
  type PaglogFakeApi,
  refusal,
} from "./helpers/paglog-fake-api.ts";

const EMPRESA = "8669ed16-61bf-41e1-a95a-35d27ea2972e";
const ACCOUNT = "b7a00000-0000-4000-8000-000000000001";
const CHARGE = "b7a00000-0000-4000-8000-0000000000c1";
const DOCUMENT = ["123", "456", "789", "01"].join("");

const route: ChargeRoute = {
  kind: "billing_account",
  reason: "active_account",
  receiverEmpresaId: EMPRESA,
  gateway: "paglog",
  environment: "sandbox",
  billingAccountId: ACCOUNT,
  accountRef: OWN_WALLET,
  ruleId: null,
};

const charge = {
  externalReference: "EVA-AVULSA-1",
  amountCents: 9990,
  dueDate: "2026-11-20",
  customer: { legalName: "Loja Sintetica Ltda", document: DOCUMENT, phone: "11987654321" },
};

const noService = () => ({ rpc: vi.fn(async () => ({ data: null, error: null })) });

function opener(api: PaglogFakeApi, over: Partial<{ empresaId: string }> = {}) {
  return vi.fn<PaglogConnectionOpener>(async (_service, scope) => ({
    client: api.client(),
    walletId: OWN_WALLET,
    connection: {
      empresaId: over.empresaId ?? scope.empresaId,
      providerCode: "paglog",
      environment: scope.environment,
      credentialSecretName: "eva_gateway/fixture",
    },
  }));
}

const registryWith = (open: PaglogConnectionOpener): ChargeProviderRegistry => ({
  ...CHARGE_PROVIDERS,
  paglog: paglogChargeOpener(open),
});

async function connected(api = paglogFakeApi()) {
  const provider = await openSubscriptionChargeProvider(
    noService(),
    route,
    "sandbox",
    null,
    registryWith(opener(api)),
  );
  if (!provider) throw new Error("provider");
  return { api, provider };
}

// Registro em memória com as regras de eva_gateway_charge_reserve e _finish que importam aqui. O
// SQL de verdade é coberto por supabase/tests/database/eva_gateway_charge_sync.test.sql.
function memoryCharges() {
  const rows = new Map<string, GatewayChargeFinish | "DISPATCHING">();
  const store: GatewayChargeStore = {
    async reserve({ externalReference }): Promise<GatewayChargeReservation> {
      const known = rows.get(externalReference);
      if (known === undefined) {
        rows.set(externalReference, "DISPATCHING");
        return { status: "RESERVED", chargeId: externalReference };
      }
      if (known === "DISPATCHING")
        return { status: "DISPATCHING", chargeId: externalReference, paymentUrl: null };
      const status =
        known.outcome === "UNCERTAIN" ? "REVIEW" : known.outcome === "OPEN" ? "OPEN" : "FAILED";
      return { status, chargeId: externalReference, paymentUrl: null };
    },
    async finish(input) {
      rows.set(input.chargeId, input);
    },
  };
  return { rows, store };
}

const issueInput = { ...charge, billingAccountId: ACCOUNT };

describe("conexão real no registro de cobrança", () => {
  it("sem conexão no registro injetado segue bloqueado: nada abre e nada sai", () => {
    expect(chargeSyncProviders(noService(), {})).toEqual([]);
    expect(paymentProviderFor("asaas")).toBeNull();
  });

  it("conexão real sem conta ativa: a leitura não abre e nada sai", async () => {
    const fetcher = vi.fn(async () => new Response("{}", { status: 500 }));
    vi.stubGlobal("Deno", { env: { get: () => "https://provedor.example.test" } });
    vi.stubGlobal("fetch", fetcher);
    try {
      const service = noService();
      const [provider] = chargeSyncProviders(service, GATEWAY_CONNECTIONS);
      await expect(
        provider?.openReader({
          chargeId: "cobranca",
          empresaId: "8669ed16-61bf-41e1-a95a-35d27ea2972e",
          environment: "sandbox",
          billingAccountId: "b7a00000-0000-4000-8000-000000000001",
          accountRef: "acc-paglog",
          externalChargeId: "externa",
        }),
      ).resolves.toBeNull();
      expect(service.rpc).toHaveBeenCalledTimes(1);
      expect(fetcher).not.toHaveBeenCalled();
    } finally {
      vi.unstubAllGlobals();
    }
  });

  it("abre o provedor real com a empresa e o ambiente da rota", async () => {
    const api = paglogFakeApi();
    const open = opener(api);
    const service = noService();
    const provider = await openSubscriptionChargeProvider(
      service,
      route,
      "sandbox",
      null,
      registryWith(open),
    );
    expect(open).toHaveBeenCalledWith(service, {
      empresaId: EMPRESA,
      environment: "sandbox",
      billingAccountId: ACCOUNT,
    });
    await expect(provider?.chargeOnce?.(charge)).resolves.toMatchObject({ chargeId: "invoice-2" });
    expect(api.callsTo("POST /invoice/pix")[0].body.split_invoice).toEqual([
      { wallet_id: OWN_WALLET, value: "99.90" },
    ]);
  });

  it("conexão que falha ao abrir vira provedor indisponível, sem detalhe", async () => {
    const open = vi.fn<PaglogConnectionOpener>(async () => {
      throw new Error("credencial do cofre");
    });
    await expect(
      openSubscriptionChargeProvider(noService(), route, "sandbox", null, registryWith(open)),
    ).resolves.toBeNull();
  });

  it("conexão de outra empresa nunca cobra pela rota", async () => {
    const open = opener(paglogFakeApi(), { empresaId: "outra-empresa" });
    await expect(
      openSubscriptionChargeProvider(noService(), route, "sandbox", null, registryWith(open)),
    ).resolves.toBeNull();
  });

  it("carteira da conexão diferente da conta da rota não abre", async () => {
    await expect(
      openPaglogProvider(opener(paglogFakeApi()), noService(), {
        empresaId: EMPRESA,
        environment: "sandbox",
        accountRef: "acc-de-outra-conta",
      }),
    ).resolves.toBeNull();
  });

  it("a leitura abre a conta exata da cobrança, inclusive suspensa", async () => {
    const open = opener(paglogFakeApi());
    const service = noService();
    const [provider] = chargeSyncProviders(service, { paglog: open });
    await provider?.openReader({
      chargeId: "cobranca",
      empresaId: EMPRESA,
      environment: "sandbox",
      billingAccountId: ACCOUNT,
      accountRef: OWN_WALLET,
      externalChargeId: "externa",
    });
    expect(open).toHaveBeenCalledWith(service, {
      empresaId: EMPRESA,
      environment: "sandbox",
      billingAccountId: ACCOUNT,
      allowSuspended: true,
    });
  });

  it("carteira só da conta da rota: outro recebedor é recusado antes do envio", async () => {
    const api = paglogFakeApi();
    const provider = await openPaglogProvider(opener(api), noService(), {
      empresaId: EMPRESA,
      environment: "sandbox",
      accountRef: OWN_WALLET,
    });
    await expect(
      provider?.createCharge({
        idempotencyKey: "chave",
        customerId: "cliente",
        externalCustomerId: "payer-1",
        amountCents: 100n,
        method: "PIX",
        dueDate: "2026-11-20",
        allocations: [{ recipientCode: "acc-de-outra-conta", amountCents: 100n }],
        metadata: {},
      }),
    ).rejects.toThrow(/Recebedor/);
    expect(api.calls).toHaveLength(0);
  });
});

describe("assinatura recusada: a API não tem recorrência", () => {
  function checkoutDeps(provider: SubscriptionChargeProvider) {
    const actions: string[] = [];
    const deps = {
      prepare: async () => ({
        subscriptionKey: "b6800000-0000-4000-8000-0000000000aa",
        empresaId: EMPRESA,
        productCode: "MOBIPEDIDOS",
      }),
      requestCancel: async () => ({}),
      command: async (action: string) => {
        actions.push(action);
        return { status: "CLAIMED" };
      },
      effectsEnabled: () => true,
      resolveRoute: async () => ({ kind: "routed" as const, route }),
      route: async (_key: string, value: ChargeRoute | null) => ({
        frozen: false,
        route: value ?? route,
      }),
      openProvider: async () => provider,
      log: vi.fn(),
    } satisfies ProductCheckoutDependencies;
    return { deps, actions };
  }

  it("checkout recusa antes do lease, com código claro e sem chamada", async () => {
    const { api, provider } = await connected();
    const { deps, actions } = checkoutDeps(provider);
    const failure = await runProductCheckout(deps, {
      product_code: "MOBIPEDIDOS",
      restaurant_id: "b6200000-0000-4000-8000-000000000001",
      plan_code: "COMPLETO",
      idempotency_key: "b6800000-0000-4000-8000-000000000001",
      customer: { legal_name: "Loja", document: DOCUMENT, phone: "11987654321" },
    }).catch((error: unknown) => error);
    expect(failure).toBeInstanceOf(ProductCheckoutError);
    expect(failure).toMatchObject({
      httpStatus: 409,
      code: "product_checkout_provider_recurrence_unsupported",
    });
    expect(actions).toEqual([]);
    expect(api.calls).toHaveLength(0);
  });

  it("issue direto também recusa, sem efeito externo", async () => {
    const { api, provider } = await connected();
    const error = await provider
      .issue({ ...charge, storeId: "loja" })
      .catch((value: unknown) => value);
    expect(provider.providerBlocked?.(error)).toBe(true);
    expect(provider.externalEffectPossible(error)).toBe(false);
    expect(api.calls).toHaveLength(0);
  });
});

describe("documento do pagador", () => {
  it("o contrato só vê token, e a API recebe o documento", async () => {
    const api = paglogFakeApi();
    const { provider } = await connected(api);
    await provider.chargeOnce?.(charge);
    expect(api.callsTo("GET /payer")[0].query.get("payer_cpfcnpj")).toBe(DOCUMENT);
    expect(api.callsTo("POST /payer")[0].body.cpfcnpj).toBe(DOCUMENT);
  });

  it("token é de uso único e não leva o documento", async () => {
    const vault = createTaxIdVault();
    const token = vault.tokenFor(DOCUMENT);
    expect(token).not.toContain(DOCUMENT);
    await expect(vault.resolve(token)).resolves.toBe(DOCUMENT);
    const error = await vault.resolve(token).catch((value: unknown) => value);
    expect(String(error)).not.toContain(DOCUMENT);
  });

  it("nada do pagador chega ao registro da cobrança nem ao log", async () => {
    const { provider } = await connected();
    const { store } = memoryCharges();
    const reserve = vi.spyOn(store, "reserve");
    const finish = vi.spyOn(store, "finish");
    const logged = vi.spyOn(console, "error").mockImplementation(() => undefined);
    await issueGatewayCharge({ store, provider }, issueInput);
    const seen = JSON.stringify([reserve.mock.calls, finish.mock.calls, logged.mock.calls]);
    expect(seen).not.toContain(DOCUMENT);
    expect(seen).not.toContain("Loja Sintetica");
    logged.mockRestore();
  });
});

describe("cobrança avulsa sem idempotência na API", () => {
  it("resposta firme abre a cobrança com o id do provedor", async () => {
    const { provider } = await connected();
    const { store, rows } = memoryCharges();
    const result = await issueGatewayCharge({ store, provider }, issueInput);
    expect(result).toMatchObject({
      status: "OPEN",
      paymentUrl: expect.stringContaining("https://"),
    });
    expect(result.pixCopyPaste).toContain("000201");
    expect(rows.get(charge.externalReference)).toMatchObject({
      outcome: "OPEN",
      externalChargeId: "invoice-2",
    });
  });

  it("boleto usa o endpoint próprio", async () => {
    const { api, provider } = await connected();
    const { store } = memoryCharges();
    const result = await issueGatewayCharge(
      { store, provider },
      { ...issueInput, method: "BOLETO" },
    );
    expect(result.status).toBe("OPEN");
    expect(result.boletoBarcode).toContain("34191");
    expect(api.callsTo("POST /transfer/boleto")).toHaveLength(1);
  });

  it("timeout vira resultado incerto: trava, nunca repete", async () => {
    const { api, provider } = await connected();
    api.overrides.set("POST /invoice/pix", () => Promise.reject(new TypeError("timeout")));
    const { store, rows } = memoryCharges();
    const first = await issueGatewayCharge({ store, provider }, issueInput);
    expect(first.status).toBe("REVIEW");
    expect(rows.get(charge.externalReference)).toMatchObject({ outcome: "UNCERTAIN" });

    api.overrides.delete("POST /invoice/pix");
    const second = await issueGatewayCharge({ store, provider }, issueInput);
    expect(second.status).toBe("REVIEW");
    expect(api.callsTo("POST /invoice/pix")).toHaveLength(1);
  });

  it("resposta ilegível depois do envio também trava", async () => {
    const { api, provider } = await connected();
    api.overrides.set("POST /invoice/pix", () => new Response("<html>", { status: 502 }));
    const { store } = memoryCharges();
    await expect(issueGatewayCharge({ store, provider }, issueInput)).resolves.toMatchObject({
      status: "REVIEW",
    });
  });

  it("recusa firme não trava: a cobrança não existe", async () => {
    const { api, provider } = await connected();
    api.overrides.set("POST /invoice/pix", () => refusal(400, "invalido"));
    const { store } = memoryCharges();
    await expect(issueGatewayCharge({ store, provider }, issueInput)).resolves.toMatchObject({
      status: "FAILED",
    });
  });

  it("falha no pagador não chega a cobrar", async () => {
    const { api, provider } = await connected();
    api.overrides.set("POST /payer", () => Promise.reject(new TypeError("timeout")));
    const { store } = memoryCharges();
    await expect(issueGatewayCharge({ store, provider }, issueInput)).resolves.toMatchObject({
      status: "FAILED",
    });
    expect(api.callsTo("POST /invoice/pix")).toHaveLength(0);
  });

  it("referência já reservada não envia de novo", async () => {
    const { api, provider } = await connected();
    const { store } = memoryCharges();
    await store.reserve({ ...issueInput, method: "PIX" });
    await expect(issueGatewayCharge({ store, provider }, issueInput)).resolves.toMatchObject({
      status: "DISPATCHING",
    });
    expect(api.calls).toHaveLength(0);
  });

  it("registro indisponível depois do envio devolve REVIEW", async () => {
    const { provider } = await connected();
    const { store } = memoryCharges();
    store.finish = () => Promise.reject(new Error("gateway_charge_finish_unavailable"));
    await expect(issueGatewayCharge({ store, provider }, issueInput)).resolves.toMatchObject({
      status: "REVIEW",
    });
  });
});

const syncItem = (externalChargeId: string, chargeId = CHARGE): ChargeSyncItem => ({
  chargeId,
  empresaId: EMPRESA,
  environment: "sandbox",
  billingAccountId: ACCOUNT,
  accountRef: OWN_WALLET,
  externalChargeId,
});

function memorySync(items: ChargeSyncItem[]) {
  const events = new Map<string, ChargeSyncCanonicalEvent>();
  const notes: [string, string, string | null][] = [];
  const store: ChargeSyncStore = {
    due: vi.fn(async () => items),
    async deliver(chargeId, event): Promise<ChargeSyncDelivery> {
      const key = `${chargeId}:${event.eventType}`;
      if (events.has(key)) return "DUPLICATE";
      events.set(key, event);
      return "DELIVERED";
    },
    async note(chargeId, outcome, reason) {
      notes.push([chargeId, outcome, reason]);
    },
  };
  return { events, notes, store };
}

async function openCharge(api: PaglogFakeApi, status: string) {
  const invoice = { invoice_id: "invoice-9", billing_type: "PIX", duedate: "2026-11-20" };
  api.invoices.set("invoice-9", { ...invoice, value: 99.9, status });
}

describe("sincronização por consulta", () => {
  const reader = (api: PaglogFakeApi) => async () => {
    const provider = paymentProviderFor("paglog", {
      client: api.client(),
      resolveRecipientWallet: async () => OWN_WALLET,
      resolveTaxId: async (token) => token,
    });
    return provider;
  };

  it("cobrança ainda aberta não gera evento", async () => {
    const api = paglogFakeApi();
    await openCharge(api, "CREATED");
    const { events, notes, store } = memorySync([syncItem("invoice-9")]);
    const receipt = await syncGatewayCharges({
      providerKey: "paglog",
      store,
      openReader: reader(api),
    });
    expect(receipt).toMatchObject({ claimed: 1, pending: 1, delivered: 0, externalEffects: false });
    expect(events.size).toBe(0);
    expect(notes).toEqual([[CHARGE, "PENDING", null]]);
    expect(api.callsTo("GET /invoice")[0].query.get("invoice_id")).toBe("invoice-9");
  });

  it("paga entrega um evento canônico, e a releitura não duplica", async () => {
    const api = paglogFakeApi();
    await openCharge(api, "PAID");
    const { events, store } = memorySync([syncItem("invoice-9")]);
    const run = () =>
      syncGatewayCharges({
        providerKey: "paglog",
        store,
        openReader: reader(api),
        now: () => new Date("2026-11-06T12:00:00.000Z"),
      });
    await expect(run()).resolves.toMatchObject({ delivered: 1, duplicates: 0 });
    await expect(run()).resolves.toMatchObject({ delivered: 0, duplicates: 1 });
    expect([...events.values()]).toEqual([
      {
        eventId: `sync:${CHARGE}:PAYMENT_CONFIRMED`,
        eventType: "PAYMENT_CONFIRMED",
        occurredAt: "2026-11-06T12:00:00.000Z",
        externalChargeId: "invoice-9",
        amountCents: "9990",
      },
    ]);
  });

  it.each([
    ["status fora da doc", { status: "CANCELED", value: 99.9, duedate: "2026-11-20" }],
    ["consulta sem valor", { status: "PAID" }],
  ])("%s não é presumido: segue aberta, sem evento", async (_case, body) => {
    const api = paglogFakeApi();
    api.overrides.set("GET /invoice", () => envelope({ billing_type: "PIX", ...body }));
    const { events, notes, store } = memorySync([syncItem("invoice-9")]);
    const receipt = await syncGatewayCharges({
      providerKey: "paglog",
      store,
      openReader: reader(api),
    });
    expect(receipt).toMatchObject({ failed: 1, delivered: 0 });
    expect(events.size).toBe(0);
    expect(notes).toEqual([[CHARGE, "FAILED", "charge_read_failed"]]);
  });

  it("uma cobrança que falha não para o lote", async () => {
    const api = paglogFakeApi();
    await openCharge(api, "PAID");
    const { events, store } = memorySync([
      syncItem("nao-existe", "b7a00000-0000-4000-8000-0000000000c2"),
      syncItem("invoice-9"),
    ]);
    const receipt = await syncGatewayCharges({
      providerKey: "paglog",
      store,
      openReader: reader(api),
    });
    expect(receipt).toMatchObject({ claimed: 2, failed: 1, delivered: 1 });
    expect(events.size).toBe(1);
  });

  it("conexão indisponível adia a cobrança e abre uma vez por conta", async () => {
    const { notes, store } = memorySync([
      syncItem("a", "b7a00000-0000-4000-8000-0000000000c3"),
      syncItem("b", "b7a00000-0000-4000-8000-0000000000c4"),
    ]);
    const openReader = vi.fn(async () => null);
    await syncGatewayCharges({ providerKey: "paglog", store, openReader });
    expect(openReader).toHaveBeenCalledTimes(1);
    expect(notes.map(([, , reason]) => reason)).toEqual([
      "connection_unavailable",
      "connection_unavailable",
    ]);
  });

  it("sem provedor conectado o worker não toca o banco", async () => {
    const service = noService();
    await expect(runGatewayChargeSync(service, chargeSyncProviders(service, {}))).resolves.toEqual({
      providers: [],
      externalEffects: false,
    });
    expect(service.rpc).not.toHaveBeenCalled();
  });

  it("rodada completa: consulta, entrega e baixa pelo processador genérico", async () => {
    const api = paglogFakeApi();
    await openCharge(api, "PAID");
    const body = new Map<string, Uint8Array>();
    const finished: unknown[] = [];
    const rpc = vi.fn(async (name: string, args: Record<string, unknown>) => {
      if (name === "eva_gateway_charge_sync_due")
        return { data: { items: [syncItem("invoice-9")] }, error: null };
      if (name === "eva_gateway_charge_sync_deliver") {
        body.set("e1", new TextEncoder().encode(JSON.stringify(args.p_canonical)));
        return { data: { delivered: true, status: "PAID" }, error: null };
      }
      if (name === "eva_gateway_event_claim")
        return {
          data: {
            events: [...body].map(([id, raw]) => ({
              id,
              rawBodyBase64: btoa(String.fromCharCode(...raw)),
              headers: {},
              origin: "sync",
            })),
          },
          error: null,
        };
      if (name === "eva_gateway_event_finish") {
        finished.push(args);
        return { data: { status: "PROCESSED", settled: true }, error: null };
      }
      return { data: null, error: new Error(name) };
    });
    const run = await runGatewayChargeSync(
      { rpc },
      chargeSyncProviders({ rpc }, { paglog: opener(api) }),
    );
    expect(run.providers[0]).toMatchObject({
      providerKey: "paglog",
      charges: { delivered: 1 },
      events: { processed: 1, settled: 1 },
    });
    expect(finished).toEqual([
      expect.objectContaining({
        p_status: "PROCESSED",
        p_effect: "charge_settlement",
        p_canonical: expect.objectContaining({
          eventType: "PAYMENT_CONFIRMED",
          externalChargeId: "invoice-9",
          amountCents: "9990",
        }),
      }),
    ]);
  });
});

describe("evento de sincronização no processador", () => {
  const run = async (event: ClaimedGatewayEvent) => {
    const finished: GatewayEventFinish[] = [];
    await processGatewayEvents({
      providerKey: "paglog",
      adapter: paglogEventAdapter,
      store: {
        claim: async () => [event],
        finish: async (input) => {
          finished.push(input);
          return { status: input.status, settled: false };
        },
      },
    });
    return finished[0];
  };
  const canonical = new TextEncoder().encode(
    JSON.stringify({
      eventId: `sync:${CHARGE}:PAYMENT_CONFIRMED`,
      eventType: "PAYMENT_CONFIRMED",
      occurredAt: "2026-11-06T12:00:00.000Z",
      externalChargeId: "invoice-9",
      amountCents: "9990",
    }),
  );

  it("corpo igual vindo de webhook continua sem baixa", async () => {
    const finish = await run({ id: "e1", rawBody: canonical, headers: {} });
    expect(finish).toMatchObject({ status: "WAITING", reason: "provider_adapter_blocked" });
  });

  it("com origem de sincronização vira baixa", async () => {
    const finish = await run({ id: "e1", rawBody: canonical, headers: {}, origin: "sync" });
    expect(finish).toMatchObject({ status: "PROCESSED", effect: "charge_settlement" });
  });

  it("corpo estranho é DEAD, sem efeito", async () => {
    const rawBody = new TextEncoder().encode("{}");
    const finish = await run({ id: "e1", rawBody, headers: {}, origin: "sync" });
    expect(finish).toMatchObject({ status: "DEAD", reason: "canonical_event_invalid" });
  });
});

describe("rota por provedor", () => {
  const snapshot = (eventsServed?: boolean) => ({
    flagEnabled: true,
    rule: null,
    accounts: [
      {
        id: ACCOUNT,
        empresaId: EMPRESA,
        gateway: "paglog",
        environment: "sandbox" as const,
        status: "active" as const,
        accountRef: OWN_WALLET,
        ...(eventsServed === undefined ? {} : { eventsServed }),
      },
    ],
    enabledProviders: ["paglog"],
    defaultAccountOwnerEmpresaId: null,
    sellerEmpresaId: EMPRESA,
    environment: "sandbox" as const,
    defaultAccountRef: () => null,
    servedConnection: null,
  });

  it("conta que o banco diz atendida recebe a rota, sem conexão do Asaas", () => {
    expect(resolveChargeRoute(snapshot(true))).toMatchObject({
      kind: "routed",
      route: { gateway: "paglog", accountRef: OWN_WALLET },
    });
  });

  it.each([[false], [undefined]])("eventsServed %s segue recusado", (served) => {
    expect(resolveChargeRoute(snapshot(served))).toEqual({
      kind: "refused",
      code: "route_account_unattended",
    });
  });

  it("o retrato do banco mantém o campo", () => {
    const parsed = parseChargeRouteSnapshot(snapshot(true));
    expect(parsed?.accounts[0].eventsServed).toBe(true);
  });
});
