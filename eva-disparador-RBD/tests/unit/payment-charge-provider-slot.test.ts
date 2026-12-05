import { readFile } from "node:fs/promises";
import { resolve } from "node:path";
import { afterEach, describe, expect, it, vi } from "vitest";
import {
  type ChargeRoute,
  parseRecordedChargeRoute,
  resolveChargeRoute,
} from "../../supabase/functions/_shared/payments/charge-routing.ts";
import { FakePaglogProvider } from "../../supabase/functions/_shared/payments/fake-paglog.ts";
import {
  GATEWAY_CODES,
  isGatewayCode,
  paymentProviderFor,
} from "../../supabase/functions/_shared/payments/gateway-routing.ts";
import { PaglogBlockedError } from "../../supabase/functions/_shared/payments/paglog-provider.ts";
import {
  CHARGE_PROVIDERS,
  type ChargeProviderRegistry,
  ChargeProviderUncertainError,
  openSubscriptionChargeProvider,
  paymentProviderChargeProvider,
  type SubscriptionChargeProvider,
} from "../../supabase/functions/_shared/payments/subscription-charge-provider.ts";
import {
  type ProductCheckoutDependencies,
  type ProductCheckoutInput,
  ProductCheckoutError,
  runProductCheckout,
  runProductCheckoutCancel,
  settleProductCancellation,
} from "../../supabase/functions/_shared/product-subscription-checkout.ts";
import {
  type ProductInboxScope,
  retryProductSubscriptionCancels,
} from "../../supabase/functions/_shared/product-subscription-inbox-worker.ts";

const EMPRESA = "8669ed16-61bf-41e1-a95a-35d27ea2972e";
const ACCOUNT = "b7a00000-0000-4000-8000-000000000001";
const KEY = "b6800000-0000-4000-8000-0000000000aa";
const REFERENCE = "EVA-MP-" + "a".repeat(32);
const DOCUMENT = "12345678000190";

const input: ProductCheckoutInput = {
  product_code: "MOBIPEDIDOS",
  restaurant_id: "b6200000-0000-4000-8000-000000000001",
  plan_code: "COMPLETO",
  idempotency_key: "b6800000-0000-4000-8000-000000000001",
  customer: { legal_name: "Loja Sintetica Ltda", document: DOCUMENT, phone: "11987654321" },
};
const customer = { legalName: "Loja Sintetica Ltda", document: DOCUMENT, phone: "11987654321" };
const charge = {
  externalReference: REFERENCE,
  amountCents: 9990,
  dueDate: "2026-11-10",
  customer,
};
const paglogRoute: ChargeRoute = {
  kind: "billing_account",
  reason: "active_account",
  receiverEmpresaId: EMPRESA,
  gateway: "paglog",
  environment: "sandbox",
  billingAccountId: ACCOUNT,
  accountRef: "acc-paglog",
  ruleId: null,
};

const noKeyService = () => ({ rpc: vi.fn(async () => ({ data: null, error: null })) });

function fakeRegistry(fake: FakePaglogProvider): ChargeProviderRegistry {
  return {
    ...CHARGE_PROVIDERS,
    paglog: ({ route }) => paymentProviderChargeProvider(fake, route),
  };
}

/** Provedor sem conexão: o adapter recusa tudo sem chamada externa. Injetado, porque o registro real tem conexão. */
const blockedRegistry: ChargeProviderRegistry = {
  ...CHARGE_PROVIDERS,
  paglog: ({ route }) => {
    const blocked = paymentProviderFor(route.gateway);
    return blocked && paymentProviderChargeProvider(blocked, route);
  },
};

async function openWith(registry: ChargeProviderRegistry, frozen?: string) {
  const provider = await openSubscriptionChargeProvider(
    noKeyService(),
    paglogRoute,
    "sandbox",
    frozen ?? null,
    registry,
  );
  if (!provider) throw new Error("provider_not_opened");
  return provider;
}

function checkoutDeps(provider: SubscriptionChargeProvider | null, claimStatus = "CLAIMED") {
  const state: { subscriptionId: string | null } = { subscriptionId: null };
  const command = vi.fn(async (action: string, payload: Record<string, unknown>) => {
    if (action === "claim") return { status: claimStatus };
    if (action === "context")
      return {
        ...charge,
        accountRef: null,
        subscriptionId: state.subscriptionId,
        openPaymentId: state.subscriptionId,
      };
    if (action === "finish") {
      state.subscriptionId = payload.subscriptionId as string;
      const first = payload.firstPayment as { invoiceUrl: string } | null;
      return first
        ? { status: "CREATED", paymentUrl: first.invoiceUrl, planActivated: false }
        : { status: "UNKNOWN", planActivated: false };
    }
    if (action === "cancel_context")
      return {
        ...charge,
        cancelStatus: "REQUESTED",
        subscriptionId: state.subscriptionId,
        accountRef: paglogRoute.accountRef,
      };
    if (action === "cancelled")
      return { status: payload.outcome, cancelStatus: "PROVIDER_CANCELLED" };
    return { recorded: true };
  });
  const deps: ProductCheckoutDependencies = {
    prepare: vi.fn(async () => ({
      subscriptionKey: KEY,
      empresaId: EMPRESA,
      productCode: "MOBIPEDIDOS",
    })),
    requestCancel: vi.fn(async () => ({
      status: "CREATED",
      cancelStatus: "REQUESTED",
      providerCancellationPending: true,
      empresaId: EMPRESA,
    })),
    command,
    effectsEnabled: vi.fn(() => true),
    resolveRoute: vi.fn(async () => ({ kind: "routed" as const, route: paglogRoute })),
    route: vi.fn(async () => ({ frozen: false, route: paglogRoute })),
    openProvider: vi.fn(async () => provider),
    log: vi.fn(),
  };
  const actions = () => command.mock.calls.map(([action]) => action);
  return { deps, actions };
}

describe("rota paglog antes de chegar ao provedor", () => {
  const routing = {
    sellerEmpresaId: EMPRESA,
    environment: "sandbox" as const,
    flagEnabled: true,
    rule: null,
    accounts: [
      {
        id: ACCOUNT,
        empresaId: EMPRESA,
        gateway: "paglog",
        environment: "sandbox" as const,
        status: "active" as const,
        accountRef: "acc-paglog",
      },
    ],
    defaultAccountOwnerEmpresaId: null,
    defaultAccountRef: () => null,
  };

  it("provedor desligado: a conta paglog não vence", () => {
    expect(
      resolveChargeRoute({
        ...routing,
        enabledProviders: ["asaas"],
        servedConnection: { empresaId: EMPRESA, accountRef: "acc-paglog" },
      }),
    ).toEqual({ kind: "refused", code: "billing_account_required" });
  });

  it("provedor ligado, mas o worker só atende a conexão Asaas: recusa", () => {
    expect(
      resolveChargeRoute({
        ...routing,
        enabledProviders: ["paglog"],
        servedConnection: { empresaId: EMPRESA, accountRef: "acc-asaas" },
      }),
    ).toEqual({ kind: "refused", code: "route_account_unattended" });
  });
});

describe("PaglogProvider bloqueado no caminho da cobrança", () => {
  it("abre pelo registro sem ler chave e só propaga o bloqueio", async () => {
    const service = noKeyService();
    const provider = await openSubscriptionChargeProvider(
      service,
      paglogRoute,
      "sandbox",
      null,
      blockedRegistry,
    );
    expect(provider).not.toBeNull();
    expect(service.rpc).not.toHaveBeenCalled();
    const issued = provider?.issue({ ...charge, storeId: input.restaurant_id });
    await expect(issued).rejects.toBeInstanceOf(PaglogBlockedError);
    await expect(provider?.cancel("cobranca")).rejects.toBeInstanceOf(PaglogBlockedError);
    await expect(
      provider?.reconcile({ ...charge, subscriptionId: "cobranca" }),
    ).rejects.toBeInstanceOf(PaglogBlockedError);
    await expect(provider?.readPix("cobranca")).resolves.toBeNull();
    expect(provider?.externalEffectPossible(new PaglogBlockedError("createCustomer"))).toBe(false);
  });

  it("checkout: lease liberado, nada gravado como cobrança, código e log seguros", async () => {
    const { deps, actions } = checkoutDeps(await openWith(blockedRegistry));
    const failure = await runProductCheckout(deps, input).catch((error: unknown) => error);
    expect(failure).toBeInstanceOf(ProductCheckoutError);
    expect(failure).toMatchObject({
      httpStatus: 503,
      code: "product_checkout_provider_unavailable",
    });
    expect((failure as Error).message).not.toMatch(/paglog|jean|sandbox/i);
    expect(actions()).toContain("failed");
    expect(actions()).not.toContain("finish");
    expect(actions()).not.toContain("unknown");
    expect(deps.log).toHaveBeenCalledWith("product_checkout_provider_failure", {
      code: "provider_blocked",
      external_effect_possible: false,
      reconciling: false,
    });
  });

  it("reconciliação incerta segue incerta: nunca libera outro POST", async () => {
    const { deps, actions } = checkoutDeps(await openWith(blockedRegistry), "UNKNOWN");
    const result = await runProductCheckout(deps, input);
    expect(result.httpStatus).toBe(202);
    expect(result.body).toMatchObject({ status: "UNKNOWN", paymentUrl: null });
    expect(actions()).toContain("unknown");
    expect(actions()).not.toContain("failed");
  });

  it("cancelamento fica pendente, sem concluir que a cobrança não existe", async () => {
    const recorded: string[] = [];
    const { outcome } = await settleProductCancellation(
      await openWith(blockedRegistry),
      { ...charge, subscriptionId: "cobranca", cancelStatus: "REQUESTED" },
      paglogRoute.accountRef,
      async (result) => {
        recorded.push(result);
        return {};
      },
    );
    expect(outcome).toBe("UNKNOWN");
    expect(recorded).toEqual(["UNKNOWN"]);
  });

  it("worker: o item fica pendente e o lote não para", async () => {
    const rpc = vi.fn(async (name: string) =>
      name === "eva_product_subscription_cancel_due"
        ? {
            data: {
              items: [
                {
                  ...charge,
                  frozen: true,
                  route: paglogRoute,
                  subscriptionKey: KEY,
                  empresaId: EMPRESA,
                  accountRef: paglogRoute.accountRef,
                  subscriptionId: "cobranca",
                  cancelStatus: "REQUESTED",
                },
              ],
            },
            error: null,
          }
        : { data: {}, error: null },
    );
    const provider = await openWith(blockedRegistry);
    const receipt = await retryProductSubscriptionCancels(
      {
        service: { rpc } as never,
        effectsEnabled: () => true,
        openProvider: async () => provider,
      },
      { empresaId: EMPRESA } as ProductInboxScope,
    );
    expect(receipt).toMatchObject({ attempted: 1, pending: 1, cancelled: 0, failed: 0 });
  });
});

describe("registro real sem credencial falha fechado", () => {
  const accountResolved = {
    billingAccountId: ACCOUNT,
    empresaId: EMPRESA,
    accountRef: "acc-paglog",
    credentialSecretName: "eva_gateway/paglog/sandbox/conta",
  };
  const baseUrl = { PAGLOG_BASE_URL: "https://provedor.example.test" };

  function world(env: Record<string, string>, account: unknown = null) {
    const fetcher = vi.fn(async () => new Response("{}", { status: 500 }));
    vi.stubGlobal("Deno", { env: { get: (name: string) => env[name] } });
    vi.stubGlobal("fetch", fetcher);
    const service = {
      rpc: vi.fn(async (name: string) => ({
        data: name === "eva_bank_connection_resolve_account" ? account : null,
        error: null,
      })),
    };
    return { fetcher, service };
  }

  afterEach(() => vi.unstubAllGlobals());

  it("o registro real usa a conexão, não o bloqueio", () => {
    expect(CHARGE_PROVIDERS.paglog).not.toBe(blockedRegistry.paglog);
  });

  it("sem conta ativa não abre, não lê segredo e nada sai", async () => {
    const { fetcher, service } = world(baseUrl);
    await expect(
      openSubscriptionChargeProvider(service, paglogRoute, "sandbox"),
    ).resolves.toBeNull();
    expect(service.rpc).toHaveBeenCalledTimes(1);
    expect(service.rpc).toHaveBeenCalledWith("eva_bank_connection_resolve_account", {
      p_billing_account_id: ACCOUNT,
      p_provider: "paglog",
      p_environment: "sandbox",
      p_allow_suspended: false,
    });
    expect(fetcher).not.toHaveBeenCalled();
  });

  it("sem endereço configurado não abre e nem consulta a conta", async () => {
    const { fetcher, service } = world({}, accountResolved);
    await expect(
      openSubscriptionChargeProvider(service, paglogRoute, "sandbox"),
    ).resolves.toBeNull();
    expect(service.rpc).not.toHaveBeenCalled();
    expect(fetcher).not.toHaveBeenCalled();
  });

  it("conta sem segredo abre, mas a chamada para antes do provedor", async () => {
    const { fetcher, service } = world(baseUrl, accountResolved);
    const provider = await openSubscriptionChargeProvider(service, paglogRoute, "sandbox");
    await expect(
      provider?.reconcile({ ...charge, subscriptionId: "cobranca" }),
    ).rejects.toBeDefined();
    expect(service.rpc).toHaveBeenCalledWith("eva_billing_account_runtime_secret", {
      p_billing_account_id: ACCOUNT,
      p_environment: "sandbox",
    });
    expect(fetcher).not.toHaveBeenCalled();
  });

  it("checkout recusa antes do lease: nada reservado e nada gravado", async () => {
    const { fetcher, service } = world(baseUrl);
    const { deps, actions } = checkoutDeps(null);
    deps.openProvider = (route) => openSubscriptionChargeProvider(service, route, "sandbox");
    const failure = await runProductCheckout(deps, input).catch((error: unknown) => error);
    expect(failure).toBeInstanceOf(ProductCheckoutError);
    expect(failure).toMatchObject({
      httpStatus: 503,
      code: "product_checkout_provider_unavailable",
    });
    expect((failure as Error).message).not.toMatch(/paglog|sandbox/i);
    expect(actions()).toEqual([]);
    expect(fetcher).not.toHaveBeenCalled();
  });
});

describe("rota paglog com o fake como provedor", () => {
  it("cria a cobrança e o checkout grava o recibo da conta da rota", async () => {
    const fake = new FakePaglogProvider();
    const created = vi.spyOn(fake, "createCharge");
    const { deps } = checkoutDeps(await openWith(fakeRegistry(fake)));
    const result = await runProductCheckout(deps, input);
    expect(result.httpStatus).toBe(200);
    expect(result.body).toMatchObject({
      status: "CREATED",
      subscriptionKey: KEY,
      pix: null,
      planActivated: false,
      externalEffects: true,
    });
    expect(result.body.paymentUrl).toMatch(/^http:\/\/localhost:8787\/mock-pay\/fake_charge_/);
    expect(created.mock.calls[0]?.[0]).toMatchObject({
      idempotencyKey: `${REFERENCE}:charge`,
      amountCents: 9990n,
      method: "PIX",
      allocations: [{ recipientCode: "acc-paglog", amountCents: 9990n }],
    });
    expect(JSON.stringify(created.mock.calls[0]?.[0].metadata)).not.toContain(DOCUMENT);
    expect(deps.command).toHaveBeenCalledWith(
      "finish",
      expect.objectContaining({ accountRef: "acc-paglog", amountCents: 9990 }),
    );
  });

  it("repetir a emissão não duplica a cobrança", async () => {
    const provider = await openWith(fakeRegistry(new FakePaglogProvider()));
    const issue = { ...charge, storeId: input.restaurant_id };
    const first = await provider.issue(issue);
    await expect(provider.issue(issue)).resolves.toEqual(first);
  });

  it("reconcilia pelo id gravado e devolve o mesmo cliente", async () => {
    const provider = await openWith(fakeRegistry(new FakePaglogProvider()));
    const first = await provider.issue({ ...charge, storeId: input.restaurant_id });
    await expect(
      provider.reconcile({ ...charge, subscriptionId: first.subscriptionId }),
    ).resolves.toEqual(first);
  });

  it("falha depois de chamar o provedor fica UNKNOWN, nunca FAILED", async () => {
    const fake = new FakePaglogProvider();
    vi.spyOn(fake, "createCharge").mockRejectedValue(new Error(`corpo com ${DOCUMENT}`));
    const { deps, actions } = checkoutDeps(await openWith(fakeRegistry(fake)));
    const result = await runProductCheckout(deps, input);
    expect(result.httpStatus).toBe(202);
    expect(result.body).toMatchObject({ status: "UNKNOWN", externalEffects: true });
    expect(actions()).toContain("unknown");
    expect(actions()).not.toContain("failed");
    expect(JSON.stringify(vi.mocked(deps.log).mock.calls)).not.toContain(DOCUMENT);
  });

  it("recusa antes do provedor não vira efeito externo", async () => {
    const provider = await openWith(fakeRegistry(new FakePaglogProvider()));
    expect(provider.externalEffectPossible(new ProductCheckoutError(503, "x"))).toBe(false);
    expect(provider.externalEffectPossible(new ChargeProviderUncertainError())).toBe(true);
  });

  it("cobrança com valor diferente do pedido é incerta", async () => {
    const fake = new FakePaglogProvider();
    const real = fake.createCharge.bind(fake);
    vi.spyOn(fake, "createCharge").mockImplementation(async (value) => ({
      ...(await real(value)),
      amountCents: 1n,
    }));
    const provider = await openWith(fakeRegistry(fake));
    await expect(
      provider.issue({ ...charge, storeId: input.restaurant_id }),
    ).rejects.toBeInstanceOf(ChargeProviderUncertainError);
  });

  it("cartão não passa: o contrato só cobra PIX aqui", async () => {
    const fake = new FakePaglogProvider();
    const called = vi.spyOn(fake, "createCustomer");
    const provider = await openWith(fakeRegistry(fake));
    await expect(
      provider.issue({ ...charge, storeId: input.restaurant_id, billingType: "CREDIT_CARD" }),
    ).rejects.toThrow("charge_provider_pix_only");
    expect(called).not.toHaveBeenCalled();
  });

  it("cancela pelo checkout e lê a cobrança cancelada", async () => {
    const fake = new FakePaglogProvider();
    const provider = await openWith(fakeRegistry(fake));
    const { deps } = checkoutDeps(provider);
    await runProductCheckout(deps, input);
    const result = await runProductCheckoutCancel(deps, KEY);
    expect(result.body).toMatchObject({ status: "CANCELLED", providerCancellationPending: false });
    const finish = vi
      .mocked(deps.command)
      .mock.calls.find(([action]) => action === "finish")?.[1] as { subscriptionId: string };
    await expect(
      provider.readCancellation({
        subscriptionId: finish.subscriptionId,
        customerId: null,
        externalReference: REFERENCE,
      }),
    ).resolves.toBe("CANCELLED");
  });

  it("sem id gravado não conclui ABSENT: o contrato não busca por referência", async () => {
    const provider = await openWith(fakeRegistry(new FakePaglogProvider()));
    const { outcome } = await settleProductCancellation(
      provider,
      { ...charge, subscriptionId: null, absentConclusive: true, cancelStatus: "REQUESTED" },
      paglogRoute.accountRef,
      async () => ({}),
    );
    expect(outcome).toBe("UNKNOWN");
  });

  it("rota presa só reconcilia e cancela: cobrar de novo é recusado", async () => {
    const fake = new FakePaglogProvider();
    const called = vi.spyOn(fake, "createCustomer");
    const provider = await openWith(fakeRegistry(fake), KEY);
    await expect(provider.issue({ ...charge, storeId: input.restaurant_id })).rejects.toThrow(
      "subscription_route_frozen_cannot_issue",
    );
    expect(called).not.toHaveBeenCalled();
  });
});

describe("registro de provedores", () => {
  it("todo gateway conhecido tem entrada no registro", () => {
    expect(Object.keys(CHARGE_PROVIDERS).sort()).toEqual([...GATEWAY_CODES].sort());
  });

  it("gateway fora da lista não entra na rota gravada", () => {
    expect(isGatewayCode("gateway_x")).toBe(false);
    expect(
      parseRecordedChargeRoute({ frozen: true, route: { ...paglogRoute, gateway: "gateway_x" } }),
    ).toBeNull();
    expect(parseRecordedChargeRoute({ frozen: true, route: paglogRoute })?.route).toEqual(
      paglogRoute,
    );
  });

  it("stark sem conta pronta e c6 sem opener recusam a cobrança, sem cair em outro provedor", async () => {
    for (const gateway of ["stark", "c6"] as const) {
      expect(isGatewayCode(gateway)).toBe(true);
      const route = { ...paglogRoute, gateway } as ChargeRoute;
      await expect(
        openSubscriptionChargeProvider(noKeyService(), route, "sandbox"),
      ).resolves.toBeNull();
    }
  });

  it("nome herdado de objeto nunca abre provedor", async () => {
    const route = { ...paglogRoute, gateway: "constructor" } as unknown as ChargeRoute;
    await expect(
      openSubscriptionChargeProvider(noKeyService(), route, "sandbox"),
    ).resolves.toBeNull();
  });

  it("provedor novo só precisa da entrada no registro", async () => {
    const next = paymentProviderChargeProvider(new FakePaglogProvider(), paglogRoute);
    const opener = vi.fn(() => next);
    const registry = { ...CHARGE_PROVIDERS, gateway_x: opener } as ChargeProviderRegistry;
    const route = { ...paglogRoute, gateway: "gateway_x" } as unknown as ChargeRoute;
    await expect(
      openSubscriptionChargeProvider(noKeyService(), route, "sandbox", null, registry),
    ).resolves.toBe(next);
    expect(opener).toHaveBeenCalledOnce();
  });

  it("a entrada lê a chave da conta só se pedir", async () => {
    const service = {
      rpc: vi.fn(async () => ({
        data: {
          gateway: "paglog",
          accountRef: "acc-paglog",
          empresaId: EMPRESA,
          apiKey: "chave-de-teste",
        },
        error: null,
      })),
    };
    const seen: (string | null)[] = [];
    const registry: ChargeProviderRegistry = {
      ...CHARGE_PROVIDERS,
      paglog: async ({ route, accountKey }) => {
        seen.push(await accountKey());
        return paymentProviderChargeProvider(new FakePaglogProvider(), route);
      },
    };
    await openSubscriptionChargeProvider(service, paglogRoute, "sandbox", null, registry);
    expect(seen).toEqual(["chave-de-teste"]);
    expect(service.rpc).toHaveBeenCalledWith("eva_billing_account_runtime_secret", {
      p_billing_account_id: ACCOUNT,
      p_environment: "sandbox",
    });
  });

  it("checkout e worker não olham o gateway", async () => {
    const files = [
      "supabase/functions/_shared/product-subscription-checkout.ts",
      "supabase/functions/_shared/product-subscription-inbox-worker.ts",
      "supabase/functions/eva-product-checkout/index.ts",
    ];
    for (const file of files) {
      const source = await readFile(resolve(process.cwd(), file), "utf8");
      expect(source).not.toMatch(/paglog/i);
      expect(source).not.toMatch(/\.gateway\b/);
    }
  });
});

describe("Asaas intocado", () => {
  const secret = {
    gateway: "asaas",
    accountRef: "acc-asaas",
    empresaId: EMPRESA,
    apiKey: "$aact_test_key",
  };
  const asaasRoute: ChargeRoute = { ...paglogRoute, gateway: "asaas", accountRef: "acc-asaas" };

  it("segue lendo a chave da conta e não passa pelo adapter genérico", async () => {
    const service = { rpc: vi.fn(async () => ({ data: secret, error: null })) };
    const provider = await openSubscriptionChargeProvider(service, asaasRoute, "sandbox");
    expect(provider).not.toBeNull();
    expect(provider?.providerBlocked).toBeUndefined();
    expect(service.rpc).toHaveBeenCalledWith("eva_billing_account_runtime_secret", {
      p_billing_account_id: ACCOUNT,
      p_environment: "sandbox",
    });
  });

  it("sem chave continua null, e o checkout recusa antes do lease", async () => {
    const service = { rpc: vi.fn(async () => ({ data: null, error: null })) };
    await expect(
      openSubscriptionChargeProvider(service, asaasRoute, "sandbox"),
    ).resolves.toBeNull();
  });

  it("rota presa continua lendo a chave pela cobrança e recusando cobrar", async () => {
    const service = { rpc: vi.fn(async () => ({ data: secret, error: null })) };
    const provider = await openSubscriptionChargeProvider(service, asaasRoute, "sandbox", KEY);
    expect(service.rpc).toHaveBeenCalledWith("eva_product_subscription_frozen_secret", {
      p_subscription_id: KEY,
      p_environment: "sandbox",
    });
    await expect(provider?.issue({ ...charge, storeId: input.restaurant_id })).rejects.toThrow(
      "subscription_route_frozen_cannot_issue",
    );
  });
});
