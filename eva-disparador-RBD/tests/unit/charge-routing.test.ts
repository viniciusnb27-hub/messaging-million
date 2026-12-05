import { readFile } from "node:fs/promises";
import { resolve } from "node:path";
import { describe, expect, it, vi } from "vitest";
import {
  type ChargeRoute,
  type ChargeRouteAccount,
  type ChargeRoutingInput,
  parseChargeRouteSnapshot,
  parseRecordedChargeRoute,
  resolveChargeRoute,
  sameChargeRoute,
} from "../../supabase/functions/_shared/payments/charge-routing.ts";
import {
  asaasSubscriptionChargeProvider,
  openSubscriptionChargeProvider,
  type SubscriptionChargeProvider,
} from "../../supabase/functions/_shared/payments/subscription-charge-provider.ts";
import {
  type ProductCheckoutDependencies,
  runProductCheckout,
  runProductCheckoutCancel,
} from "../../supabase/functions/_shared/product-subscription-checkout.ts";

const SELLER = "8669ed16-61bf-41e1-a95a-35d27ea2972e";
const RECEIVER = "b7000000-0000-4000-8000-000000000002";
const ACCOUNT = "b7a00000-0000-4000-8000-000000000001";
const RULE = "b7b00000-0000-4000-8000-000000000001";
const KEY = "b6800000-0000-4000-8000-0000000000aa";

const account = (overrides: Partial<ChargeRouteAccount> = {}): ChargeRouteAccount => ({
  id: ACCOUNT,
  empresaId: RECEIVER,
  gateway: "asaas",
  environment: "sandbox",
  status: "active",
  accountRef: "acc-recebedora",
  ...overrides,
});

const routing = (overrides: Partial<ChargeRoutingInput> = {}): ChargeRoutingInput => ({
  sellerEmpresaId: SELLER,
  environment: "sandbox",
  flagEnabled: true,
  rule: { id: RULE, receiverEmpresaId: RECEIVER, billingAccountId: ACCOUNT },
  accounts: [account()],
  enabledProviders: ["asaas"],
  defaultAccountOwnerEmpresaId: SELLER,
  defaultAccountRef: () => "acc-padrao",
  servedConnection: { empresaId: RECEIVER, accountRef: "acc-recebedora" },
  ...overrides,
});

const servedDefault = { empresaId: SELLER, accountRef: "acc-padrao" };
const servedSeller = { empresaId: SELLER, accountRef: "acc-recebedora" };

describe("resolveChargeRoute", () => {
  it("flag off: ignores the rule, the seller receives in the default account", () => {
    expect(
      resolveChargeRoute(routing({ flagEnabled: false, servedConnection: servedDefault })),
    ).toEqual({
      kind: "routed",
      route: {
        kind: "default_account",
        reason: "flag_off",
        receiverEmpresaId: SELLER,
        gateway: "asaas",
        environment: "sandbox",
        billingAccountId: null,
        accountRef: "acc-padrao",
        ruleId: null,
      },
    });
  });

  it("flag off: a seller that does not own the default account is refused", () => {
    expect(
      resolveChargeRoute(routing({ flagEnabled: false, defaultAccountOwnerEmpresaId: RECEIVER })),
    ).toEqual({ kind: "refused", code: "billing_account_required" });
  });

  it("flag on with a rule: receiver and account come from the rule", () => {
    expect(resolveChargeRoute(routing())).toEqual({
      kind: "routed",
      route: {
        kind: "billing_account",
        reason: "rule",
        receiverEmpresaId: RECEIVER,
        gateway: "asaas",
        environment: "sandbox",
        billingAccountId: ACCOUNT,
        accountRef: "acc-recebedora",
        ruleId: RULE,
      },
    });
  });

  it.each([
    ["suspended", account({ status: "suspended" })],
    ["from another environment", account({ environment: "production" })],
    ["of a disabled provider", account({ gateway: "paglog" })],
  ])("a rule account %s refuses and never falls back to the default account", (_case, item) => {
    const decision = resolveChargeRoute(
      routing({
        accounts: [item],
        rule: { id: RULE, receiverEmpresaId: SELLER, billingAccountId: ACCOUNT },
      }),
    );
    expect(decision).toEqual({ kind: "refused", code: "route_account_unavailable" });
  });

  it("flag on without a rule: the seller's own active account wins over the default", () => {
    const decision = resolveChargeRoute(
      routing({
        rule: null,
        accounts: [account({ empresaId: SELLER })],
        servedConnection: servedSeller,
      }),
    );
    expect(decision).toMatchObject({
      route: {
        kind: "billing_account",
        reason: "active_account",
        receiverEmpresaId: SELLER,
        billingAccountId: ACCOUNT,
      },
    });
  });

  it("flag on without a rule or account: stays on the default account", () => {
    expect(
      resolveChargeRoute(routing({ rule: null, accounts: [], servedConnection: servedDefault })),
    ).toMatchObject({
      route: { kind: "default_account", reason: "no_active_account", receiverEmpresaId: SELLER },
    });
  });

  it("a rule without an account uses the receiver's active account", () => {
    const decision = resolveChargeRoute(
      routing({ rule: { id: RULE, receiverEmpresaId: RECEIVER, billingAccountId: null } }),
    );
    expect(decision).toMatchObject({
      route: { reason: "rule", receiverEmpresaId: RECEIVER, billingAccountId: ACCOUNT },
    });
  });

  it("the default account without a configured connection is unavailable", () => {
    expect(
      resolveChargeRoute(routing({ flagEnabled: false, defaultAccountRef: () => null })),
    ).toEqual({ kind: "refused", code: "provider_unavailable" });
  });

  it("another provider enabled later routes without any checkout change", () => {
    const decision = resolveChargeRoute(
      routing({
        accounts: [account({ gateway: "paglog", accountRef: "acc-paglog" })],
        enabledProviders: ["asaas", "paglog"],
        servedConnection: { empresaId: RECEIVER, accountRef: "acc-paglog" },
      }),
    );
    expect(decision).toMatchObject({ route: { gateway: "paglog", accountRef: "acc-paglog" } });
  });
});

describe("resolveChargeRoute: only the connection the inbox worker reads", () => {
  it.each([
    ["no connection is served", null],
    ["another account of the receiver", { empresaId: RECEIVER, accountRef: "acc-outra" }],
    ["the same account under another empresa", { empresaId: SELLER, accountRef: "acc-recebedora" }],
  ])("refuses the route when %s", (_case, servedConnection) => {
    expect(resolveChargeRoute(routing({ servedConnection }))).toEqual({
      kind: "refused",
      code: "route_account_unattended",
    });
  });

  it("refuses the default account too when the worker reads another one", () => {
    expect(resolveChargeRoute(routing({ flagEnabled: false, accounts: [], rule: null }))).toEqual({
      kind: "refused",
      code: "route_account_unattended",
    });
  });
});

describe("route parsing is fail-closed", () => {
  const snapshot = {
    flagEnabled: true,
    rule: null,
    accounts: [account()],
    enabledProviders: ["asaas"],
    defaultAccountOwnerEmpresaId: SELLER,
  };

  it("reads the database snapshot", () => {
    expect(parseChargeRouteSnapshot(snapshot)).toEqual(snapshot);
  });

  it.each([
    ["not an object", null],
    ["no flag", { ...snapshot, flagEnabled: "true" }],
    ["accounts missing", { ...snapshot, accounts: undefined }],
    ["account without ref", { ...snapshot, accounts: [{ ...account(), accountRef: "" }] }],
    ["bad rule", { ...snapshot, rule: { id: RULE } }],
  ])("refuses a snapshot with %s", (_case, value) => {
    expect(parseChargeRouteSnapshot(value)).toBeNull();
  });

  it("refuses a recorded route of an unknown provider or without a frozen marker", () => {
    expect(parseRecordedChargeRoute({ route: null })).toBeNull();
    expect(
      parseRecordedChargeRoute({
        frozen: true,
        route: {
          kind: "billing_account",
          reason: "rule",
          receiverEmpresaId: RECEIVER,
          gateway: "gateway_x",
          environment: "sandbox",
          billingAccountId: ACCOUNT,
          accountRef: "acc",
          ruleId: RULE,
        },
      }),
    ).toBeNull();
    expect(parseRecordedChargeRoute({ frozen: false, route: null })).toEqual({
      frozen: false,
      route: null,
    });
  });
});

const defaultRoute: ChargeRoute = {
  kind: "default_account",
  reason: "flag_off",
  receiverEmpresaId: SELLER,
  gateway: "asaas",
  environment: "sandbox",
  billingAccountId: null,
  accountRef: "acc-padrao",
  ruleId: null,
};
const accountRoute: ChargeRoute = {
  kind: "billing_account",
  reason: "rule",
  receiverEmpresaId: RECEIVER,
  gateway: "asaas",
  environment: "sandbox",
  billingAccountId: ACCOUNT,
  accountRef: "acc-recebedora",
  ruleId: RULE,
};

describe("openSubscriptionChargeProvider", () => {
  const client = (data: unknown, error: unknown = null) => ({
    rpc: vi.fn(async () => ({ data, error })),
  });
  const secret = {
    gateway: "asaas",
    accountRef: "acc-recebedora",
    empresaId: RECEIVER,
    apiKey: "$aact_test_key",
  };

  it("a provider outside the registry cannot charge and no key is read", async () => {
    const service = client(secret);
    const route = { ...accountRoute, gateway: "gateway_x" } as unknown as ChargeRoute;
    await expect(openSubscriptionChargeProvider(service, route, "sandbox")).resolves.toBeNull();
    expect(service.rpc).not.toHaveBeenCalled();
  });

  it("a recorded sandbox route never opens under another environment", async () => {
    const service = client(secret);
    await expect(
      openSubscriptionChargeProvider(service, accountRoute, "production"),
    ).resolves.toBeNull();
    expect(service.rpc).not.toHaveBeenCalled();
  });

  it("reads the key of the route's account", async () => {
    const service = client(secret);
    await expect(
      openSubscriptionChargeProvider(service, accountRoute, "sandbox"),
    ).resolves.not.toBeNull();
    expect(service.rpc).toHaveBeenCalledWith("eva_billing_account_runtime_secret", {
      p_billing_account_id: ACCOUNT,
      p_environment: "sandbox",
    });
  });

  it.each([
    ["another account ref", { ...secret, accountRef: "acc-x" }],
    ["another empresa", { ...secret, empresaId: SELLER }],
    ["another gateway", { ...secret, gateway: "paglog" }],
    ["an empty key", { ...secret, apiKey: " " }],
  ])("refuses a key that came back with %s", async (_case, data) => {
    await expect(
      openSubscriptionChargeProvider(client(data), accountRoute, "sandbox"),
    ).resolves.toBeNull();
  });

  it("a frozen route reads its key through the charge, so a suspension cannot strand it", async () => {
    const service = client(secret);
    const provider = await openSubscriptionChargeProvider(service, accountRoute, "sandbox", KEY);
    expect(service.rpc).toHaveBeenCalledWith("eva_product_subscription_frozen_secret", {
      p_subscription_id: KEY,
      p_environment: "sandbox",
    });
    expect(service.rpc).not.toHaveBeenCalledWith(
      "eva_billing_account_runtime_secret",
      expect.anything(),
    );
    expect(provider).not.toBeNull();
    await expect(
      provider!.issue({
        storeId: KEY,
        externalReference: "EVA-MP-" + "a".repeat(32),
        amountCents: 9990,
        dueDate: "2026-11-03",
        customer: { legalName: "Loja", document: "12345678000190", phone: "11987654321" },
      }),
    ).rejects.toThrow("subscription_route_frozen_cannot_issue");
  });

  it("binds the customer to the store: the same document in two stores has two mappings", async () => {
    const claims: unknown[] = [];
    const service = {
      rpc: vi.fn(async (name: string, args?: Record<string, unknown>) => {
        if (name === "eva_asaas_customer_claim") {
          claims.push(args?.p_document_sha256);
          return { data: { status: "BUSY" }, error: null };
        }
        return { data: null, error: null };
      }),
    };
    const fetcher = vi.fn(
      async () => new Response(JSON.stringify({ data: [], hasMore: false }), { status: 200 }),
    );
    const provider = asaasSubscriptionChargeProvider(
      "$aact_test_key",
      service,
      fetcher as unknown as typeof fetch,
    );
    const charge = {
      externalReference: "EVA-MP-" + "a".repeat(32),
      amountCents: 9990,
      dueDate: "2026-11-03",
      customer: { legalName: "Loja", document: "12345678000190", phone: "11987654321" },
    };
    await provider.issue({ ...charge, storeId: "loja-a" }).catch(() => null);
    await provider.issue({ ...charge, storeId: "loja-b" }).catch(() => null);
    expect(claims).toHaveLength(2);
    expect(claims[0]).not.toBe(claims[1]);
  });

  it("the default account only opens for its owner, before the key is read", async () => {
    const service = client({ allowed: false, reason: "billing_account_required" });
    await expect(
      openSubscriptionChargeProvider(service, defaultRoute, "sandbox"),
    ).resolves.toBeNull();
    expect(service.rpc).toHaveBeenCalledTimes(1);
    expect(service.rpc).toHaveBeenCalledWith("eva_billing_default_account_allowed", {
      p_empresa_id: SELLER,
    });
  });

  it("the Asaas adapter sends the route's key to the mocked sandbox, never the network", async () => {
    const fetcher = vi.fn(async () => new Response("{}", { status: 200 }));
    const provider = asaasSubscriptionChargeProvider(
      "$aact_test_key",
      client(null),
      fetcher as typeof fetch,
    );
    await provider.cancel("sub_1").catch(() => null);
    const [, init] = fetcher.mock.calls[0] as unknown as [string, RequestInit];
    expect(JSON.stringify(init.headers)).toContain("$aact_test_key");
  });
});

/** Fake provider: the checkout runs end to end with no Asaas at all. */
function fakeProvider(): SubscriptionChargeProvider {
  const payment = {
    paymentId: "pay_fake",
    invoiceUrl: "https://www.asaas.com/i/fake",
    amountCents: 9990,
    dueDate: "2026-11-03",
    externalReference: "EVA-MP-" + "a".repeat(32),
    customerId: "cus_fake",
    subscriptionId: "sub_fake",
  };
  const receipt = {
    status: "CREATED" as const,
    subscriptionId: "sub_fake",
    customerId: "cus_fake",
    payment,
  };
  return {
    issue: vi.fn(async () => receipt),
    reconcile: vi.fn(async () => receipt),
    readPix: vi.fn(async () => null),
    cancel: vi.fn(async () => "CANCELLED" as const),
    readCancellation: vi.fn(async () => "ACTIVE" as const),
    externalEffectPossible: () => false,
  };
}

function checkout(overrides: Partial<ProductCheckoutDependencies> = {}) {
  const provider = fakeProvider();
  let recorded: ChargeRoute | null = null;
  const command = vi.fn(async (action: string, payload: Record<string, unknown>) => {
    if (action === "claim") return { status: "CLAIMED" };
    if (action === "context")
      return {
        externalReference: "EVA-MP-" + "a".repeat(32),
        amountCents: 9990,
        dueDate: "2026-11-03",
        accountRef: null,
        subscriptionId: null,
        customer: { legalName: "Loja", document: "12345678000190", phone: "11987654321" },
      };
    if (action === "finish")
      return {
        status: "CREATED",
        paymentUrl: "https://www.asaas.com/i/fake",
        planActivated: false,
        accountRef: payload.accountRef,
      };
    if (action === "cancel_context")
      return { subscriptionId: "sub_fake", accountRef: recorded?.accountRef };
    return { status: "CANCELLED", cancelStatus: "PROVIDER_CANCELLED" };
  });
  const deps: ProductCheckoutDependencies = {
    prepare: vi.fn(async () => ({
      subscriptionKey: KEY,
      empresaId: SELLER,
      productCode: "MOBIPEDIDOS",
    })),
    requestCancel: vi.fn(async () => ({
      status: "CREATED",
      cancelStatus: "REQUESTED",
      providerCancellationPending: true,
      empresaId: SELLER,
    })),
    command,
    effectsEnabled: vi.fn(() => true),
    resolveRoute: vi.fn(async () => ({ kind: "routed" as const, route: accountRoute })),
    route: vi.fn(async (_key: string, route: ChargeRoute | null) => {
      if (route) recorded = route;
      return { frozen: false, route: recorded };
    }),
    openProvider: vi.fn(async () => provider),
    log: vi.fn(),
    ...overrides,
  };
  return { deps, provider, command, setRecorded: (route: ChargeRoute) => (recorded = route) };
}

const input = {
  product_code: "MOBIPEDIDOS" as const,
  restaurant_id: "b6200000-0000-4000-8000-000000000001",
  plan_code: "COMPLETO" as const,
  idempotency_key: "b6800000-0000-4000-8000-000000000001",
  customer: { legal_name: "Loja", document: "12345678000190", phone: "11987654321" },
};

describe("checkout through the routing layer", () => {
  it("records the decision before the lease and charges the routed account", async () => {
    const { deps, provider, command } = checkout();
    const result = await runProductCheckout(deps, input);
    expect(result.body).toMatchObject({ status: "CREATED", externalEffects: true });
    expect(deps.route).toHaveBeenCalledWith(KEY, accountRoute);
    const recordOrder = (deps.route as ReturnType<typeof vi.fn>).mock.invocationCallOrder[1];
    expect(recordOrder).toBeLessThan(command.mock.invocationCallOrder[0]);
    expect(deps.openProvider).toHaveBeenCalledWith(accountRoute);
    expect(provider.issue).toHaveBeenCalledTimes(1);
    expect(command.mock.calls.find(([action]) => action === "finish")?.[1]).toMatchObject({
      accountRef: "acc-recebedora",
    });
  });

  it("a refused route stops before the lease and before any provider", async () => {
    const { deps, command } = checkout({
      resolveRoute: vi.fn(async () => ({
        kind: "refused" as const,
        code: "route_account_unavailable" as const,
      })),
    });
    await expect(runProductCheckout(deps, input)).rejects.toMatchObject({
      httpStatus: 409,
      code: "product_checkout_route_account_unavailable",
    });
    expect(deps.openProvider).not.toHaveBeenCalled();
    expect(command).not.toHaveBeenCalled();
  });

  it("a receiver without its own checkout permit is refused", async () => {
    const { deps, command } = checkout({
      effectsEnabled: vi.fn((empresaId: string) => empresaId === SELLER),
    });
    await expect(runProductCheckout(deps, input)).rejects.toMatchObject({
      code: "product_checkout_route_receiver_not_authorized",
    });
    expect(command).not.toHaveBeenCalled();
  });

  it("a provider with no adapter stops before the lease", async () => {
    const { deps, command } = checkout({ openProvider: vi.fn(async () => null) });
    await expect(runProductCheckout(deps, input)).rejects.toMatchObject({
      httpStatus: 503,
      code: "product_checkout_provider_unavailable",
    });
    expect(command).not.toHaveBeenCalled();
  });

  it("a frozen charge keeps its route: no new decision after the rule changed", async () => {
    const { deps, provider } = checkout({
      route: vi.fn(async () => ({ frozen: true, route: defaultRoute })),
      command: vi.fn(async (action: string) =>
        action === "claim"
          ? { status: "UNKNOWN" }
          : action === "context"
            ? {
                externalReference: "EVA-MP-" + "a".repeat(32),
                amountCents: 9990,
                dueDate: "2026-11-03",
                accountRef: null,
                customer: { legalName: "Loja", document: "12345678000190", phone: "11987654321" },
              }
            : {
                status: "CREATED",
                paymentUrl: "https://www.asaas.com/i/fake",
                planActivated: false,
              },
      ),
    });
    await runProductCheckout(deps, input);
    expect(deps.resolveRoute).not.toHaveBeenCalled();
    expect(deps.openProvider).toHaveBeenCalledWith(defaultRoute, KEY);
    expect(provider.reconcile).toHaveBeenCalledTimes(1);
    expect(provider.issue).not.toHaveBeenCalled();
  });

  it("never charges when another request recorded a different route before the lease", async () => {
    const route = vi
      .fn<ProductCheckoutDependencies["route"]>()
      .mockResolvedValueOnce({ frozen: false, route: null })
      .mockResolvedValueOnce({ frozen: false, route: accountRoute })
      .mockResolvedValueOnce({ frozen: true, route: defaultRoute });
    const { deps, provider, command } = checkout({ route });
    await expect(runProductCheckout(deps, input)).rejects.toMatchObject({
      code: "product_checkout_context_unavailable",
    });
    expect(provider.issue).not.toHaveBeenCalled();
    expect(command.mock.calls.map(([action]) => action)).toEqual(["claim", "failed"]);
  });

  it("cancels in the account recorded on the charge, not the current rule", async () => {
    const { deps, provider, setRecorded } = checkout();
    setRecorded(defaultRoute);
    const result = await runProductCheckoutCancel(deps, KEY);
    expect(deps.resolveRoute).not.toHaveBeenCalled();
    expect(deps.openProvider).toHaveBeenCalledWith(defaultRoute, KEY);
    expect(provider.cancel).toHaveBeenCalledWith("sub_fake");
    expect(result.body).toMatchObject({ providerCancellationPending: false });
  });

  it("without a recorded route the cancellation stays pending and touches nothing", async () => {
    const { deps, provider } = checkout();
    const result = await runProductCheckoutCancel(deps, KEY);
    expect(provider.cancel).not.toHaveBeenCalled();
    expect(result.body).toMatchObject({ providerCancellationPending: true });
  });

  it("compares routes by receiver and destination", () => {
    expect(sameChargeRoute(defaultRoute, { ...defaultRoute, reason: "no_active_account" })).toBe(
      true,
    );
    expect(sameChargeRoute(defaultRoute, accountRoute)).toBe(false);
    expect(sameChargeRoute(null, defaultRoute)).toBe(false);
  });
});

describe("payment routing migration", () => {
  it("starts off, with no rule and service-only RPCs", async () => {
    const sql = await readFile(
      resolve(process.cwd(), "supabase/migrations/20261106153020_eva_payment_routing.sql"),
      "utf8",
    );
    expect(sql).toContain("('eva.payment_routing', false)");
    expect(sql).not.toMatch(/insert into private\.eva_payment_route_rules/);
    expect(sql).not.toMatch(/update private\.eva_billing_providers/);
    expect(sql).not.toMatch(/grant execute[^\n]*to (?:authenticated|anon|public)/);
    expect(sql).toContain("-- dono:");
  });
});
