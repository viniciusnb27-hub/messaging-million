import { readFile } from "node:fs/promises";
import { resolve } from "node:path";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import {
  type ProductCheckoutDependencies,
  type ProductCheckoutInput,
  runProductCheckout,
  runProductCheckoutCancel,
} from "../../supabase/functions/_shared/product-subscription-checkout.ts";
import type { ChargeRoute } from "../../supabase/functions/_shared/payments/charge-routing.ts";
import { asaasSubscriptionChargeProvider } from "../../supabase/functions/_shared/payments/subscription-charge-provider.ts";
import { isCheckoutEffectsEnabled } from "../../supabase/functions/_shared/finance-sale-checkout-command.ts";

/**
 * "Nada cobra no deploy": a edge eva-product-checkout só chega ao Asaas com
 * TODAS as travas abertas. Aqui os adaptadores reais do Asaas rodam com um
 * fetch espião (nunca a rede) e a permissão real de checkout lê o env; sem a
 * entrada exata {empresa, MOBIPEDIDOS} nenhuma requisição sai. As travas do
 * banco (flag eva_paid_checkout, produto vendável, merchant_owner, loja
 * provisionada) estão no pgTAP eva_product_checkout_mobipedidos; aqui o
 * prepare que recusa simula cada uma delas.
 */

const MOBIMEDICAL = "8669ed16-61bf-41e1-a95a-35d27ea2972e";
const OTHER_EMPRESA = "b6000000-0000-4000-8000-000000000001";
const KEY = "b6800000-0000-4000-8000-0000000000aa";
const input: ProductCheckoutInput = {
  product_code: "MOBIPEDIDOS",
  restaurant_id: "b6200000-0000-4000-8000-000000000001",
  plan_code: "COMPLETO",
  idempotency_key: "b6800000-0000-4000-8000-000000000001",
  customer: { legal_name: "Loja Sintetica Ltda", document: "12345678000190", phone: "11987654321" },
};

const auth = (entries: unknown) => JSON.stringify(entries);
const entry = (empresaId: string, productCode: string, enabled = true) => ({
  empresaId,
  productCode,
  enabled,
});

// Production today already has the MobiMedical checkout permit; it must not open MobiPedidos.
const MOBIMEDICAL_PERMIT_ONLY = {
  EVA_ASAAS_CHECKOUT_ENABLED: "true",
  EVA_ASAAS_CHECKOUT_AUTHORIZATIONS: auth([entry(MOBIMEDICAL, "MOBIMEDICAL")]),
};

const closedEnvironments: Array<[string, Record<string, string | undefined>]> = [
  ["no checkout env at all (default)", {}],
  ["switch off", { EVA_ASAAS_CHECKOUT_ENABLED: "false" }],
  ["switch with wrong casing", { EVA_ASAAS_CHECKOUT_ENABLED: "TRUE" }],
  ["switch as 1", { EVA_ASAAS_CHECKOUT_ENABLED: "1" }],
  ["switch on without authorizations", { EVA_ASAAS_CHECKOUT_ENABLED: "true" }],
  [
    "switch on with an empty list",
    { EVA_ASAAS_CHECKOUT_ENABLED: "true", EVA_ASAAS_CHECKOUT_AUTHORIZATIONS: "[]" },
  ],
  [
    "switch on with malformed authorizations",
    { EVA_ASAAS_CHECKOUT_ENABLED: "true", EVA_ASAAS_CHECKOUT_AUTHORIZATIONS: "{" },
  ],
  ["only the MobiMedical permit that production already has", MOBIMEDICAL_PERMIT_ONLY],
  [
    "MOBIPEDIDOS authorized for another empresa",
    {
      EVA_ASAAS_CHECKOUT_ENABLED: "true",
      EVA_ASAAS_CHECKOUT_AUTHORIZATIONS: auth([entry(OTHER_EMPRESA, "MOBIPEDIDOS")]),
    },
  ],
  [
    "MOBIPEDIDOS entry disabled",
    {
      EVA_ASAAS_CHECKOUT_ENABLED: "true",
      EVA_ASAAS_CHECKOUT_AUTHORIZATIONS: auth([entry(MOBIMEDICAL, "MOBIPEDIDOS", false)]),
    },
  ],
  [
    "ambiguous duplicate MOBIPEDIDOS entries",
    {
      EVA_ASAAS_CHECKOUT_ENABLED: "true",
      EVA_ASAAS_CHECKOUT_AUTHORIZATIONS: auth([
        entry(MOBIMEDICAL, "MOBIPEDIDOS"),
        entry(MOBIMEDICAL, "MOBIPEDIDOS"),
      ]),
    },
  ],
  [
    "MOBIPEDIDOS entry with an extra key",
    {
      EVA_ASAAS_CHECKOUT_ENABLED: "true",
      EVA_ASAAS_CHECKOUT_AUTHORIZATIONS: auth([{ ...entry(MOBIMEDICAL, "MOBIPEDIDOS"), x: 1 }]),
    },
  ],
  [
    "exact MOBIPEDIDOS entry but the switch absent",
    { EVA_ASAAS_CHECKOUT_AUTHORIZATIONS: auth([entry(MOBIMEDICAL, "MOBIPEDIDOS")]) },
  ],
];

const OPEN_ENVIRONMENT = {
  EVA_ASAAS_CHECKOUT_ENABLED: "true",
  EVA_ASAAS_CHECKOUT_AUTHORIZATIONS: auth([
    entry(MOBIMEDICAL, "MOBIMEDICAL"),
    entry(MOBIMEDICAL, "MOBIPEDIDOS"),
  ]),
};

let asaas: ReturnType<typeof vi.fn>;
let globalFetch: ReturnType<typeof vi.spyOn>;

beforeEach(() => {
  // Any provider request is recorded and answered with an error: never the network.
  asaas = vi.fn(async () => new Response("{}", { status: 503 }));
  globalFetch = vi.spyOn(globalThis, "fetch").mockImplementation(async () => {
    throw new Error("network_forbidden_in_test");
  });
});

afterEach(() => {
  globalFetch.mockRestore();
});

const route: ChargeRoute = {
  kind: "default_account",
  reason: "flag_off",
  receiverEmpresaId: MOBIMEDICAL,
  gateway: "asaas",
  environment: "production",
  billingAccountId: null,
  accountRef: "acc-eva",
  ruleId: null,
};

function realDeps(
  env: Record<string, string | undefined>,
  overrides: Partial<ProductCheckoutDependencies> = {},
) {
  const command = vi.fn(async (action: string) => {
    if (action === "claim") return { status: "CLAIMED" };
    if (action === "context")
      return {
        subscriptionKey: KEY,
        externalReference: "EVA-MP-" + "a".repeat(32),
        amountCents: 9990,
        dueDate: "2026-11-05",
        accountRef: null,
        subscriptionId: null,
        customer: {
          legalName: "Loja Sintetica Ltda",
          document: "12345678000190",
          phone: "11987654321",
        },
      };
    return { status: "UNKNOWN", planActivated: false };
  });
  // The real Asaas adapters, bound to the spy.
  const openProvider = vi.fn(async () =>
    asaasSubscriptionChargeProvider(
      "$aact_test_token_never_sent",
      {
        rpc: async (name: string) => ({
          data:
            name === "eva_asaas_customer_claim" ? { status: "LEASED", leaseToken: "lease" } : {},
          error: null,
        }),
      },
      asaas as unknown as typeof fetch,
    ),
  );
  const deps: ProductCheckoutDependencies = {
    // The database already passed its gates in these cases (flag, product, owner, store).
    prepare: vi.fn(async () => ({
      subscriptionKey: KEY,
      empresaId: MOBIMEDICAL,
      productCode: "MOBIPEDIDOS",
      status: "DRAFT",
    })),
    requestCancel: vi.fn(async () => ({
      status: "CREATED",
      cancelStatus: "REQUESTED",
      appliedPlanCode: "FREE",
      providerCancellationPending: true,
      empresaId: MOBIMEDICAL,
    })),
    command,
    // The real permit, reading only the given environment.
    effectsEnabled: (empresaId) => isCheckoutEffectsEnabled(env, empresaId, "MOBIPEDIDOS"),
    resolveRoute: vi.fn(async () => ({ kind: "routed" as const, route })),
    route: vi.fn(async () => ({ frozen: false, route })),
    openProvider,
    log: vi.fn(),
    ...overrides,
  };
  return { deps, command, openProvider };
}

describe("MobiPedidos checkout: no Asaas call unless every gate is open", () => {
  it.each(closedEnvironments)(
    "subscribe with %s: draft only, no token, no lease, no request",
    async (_case, env) => {
      const { deps, command, openProvider } = realDeps(env);
      const result = await runProductCheckout(deps, input);
      expect(result).toEqual({
        httpStatus: 200,
        body: {
          planActivated: false,
          blindRetryAllowed: false,
          externalEffects: false,
          status: "DRAFT_PREPARED",
          subscriptionKey: KEY,
          paymentUrl: null,
          pix: null,
        },
      });
      expect(openProvider).not.toHaveBeenCalled();
      expect(command).not.toHaveBeenCalled();
      expect(asaas).not.toHaveBeenCalled();
      expect(globalFetch).not.toHaveBeenCalled();
    },
  );

  it.each(closedEnvironments)(
    "cancel with %s: the store goes back to FREE in the database, no DELETE",
    async (_case, env) => {
      const { deps, command, openProvider } = realDeps(env);
      const result = await runProductCheckoutCancel(deps, KEY);
      expect(result.body).toMatchObject({
        providerCancellationPending: true,
        externalEffects: false,
        appliedPlanCode: "FREE",
      });
      expect(openProvider).not.toHaveBeenCalled();
      expect(command).not.toHaveBeenCalled();
      expect(asaas).not.toHaveBeenCalled();
      expect(globalFetch).not.toHaveBeenCalled();
    },
  );

  it.each([
    ["the flag eva_paid_checkout is off or has no seller", "product_checkout_not_sellable"],
    ["MOBIPEDIDOS is not sellable/billable", "product_checkout_not_sellable"],
    ["the caller is not the store merchant_owner", "MP-BILLING-403-FORBIDDEN"],
    ["the store is not provisioned", "product_checkout_store_not_provisioned"],
    ["the plan is not approved", "product_checkout_plan_not_approved"],
  ])(
    "even with the env permit open, a database refusal (%s) stops before any provider step",
    async (_case, code) => {
      const effectsEnabled = vi.fn(() => true);
      const { deps, command, openProvider } = realDeps(OPEN_ENVIRONMENT, {
        prepare: vi.fn(async () => {
          throw new Error(code);
        }),
        effectsEnabled,
      });
      await expect(runProductCheckout(deps, input)).rejects.toThrow(code);
      expect(effectsEnabled).not.toHaveBeenCalled();
      expect(openProvider).not.toHaveBeenCalled();
      expect(command).not.toHaveBeenCalled();
      expect(asaas).not.toHaveBeenCalled();
    },
  );

  it("refuses a prepared context that is not MOBIPEDIDOS before the permit", async () => {
    const { deps, openProvider } = realDeps(OPEN_ENVIRONMENT, {
      prepare: vi.fn(async () => ({
        subscriptionKey: KEY,
        empresaId: MOBIMEDICAL,
        productCode: "MOBIMEDICAL",
      })),
    });
    await expect(runProductCheckout(deps, input)).rejects.toMatchObject({
      code: "product_checkout_context_unavailable",
    });
    expect(openProvider).not.toHaveBeenCalled();
    expect(asaas).not.toHaveBeenCalled();
  });

  it("without the singleton Asaas connection: 409, no token, no request", async () => {
    const { deps, openProvider, command } = realDeps(OPEN_ENVIRONMENT, {
      resolveRoute: vi.fn(async () => ({
        kind: "refused" as const,
        code: "provider_unavailable" as const,
      })),
    });
    await expect(runProductCheckout(deps, input)).rejects.toMatchObject({
      httpStatus: 409,
      code: "product_checkout_provider_unavailable",
    });
    expect(openProvider).not.toHaveBeenCalled();
    expect(command).not.toHaveBeenCalled();
    expect(asaas).not.toHaveBeenCalled();
  });

  it("without the runtime token: 503, no lease, no request", async () => {
    const { deps, command } = realDeps(OPEN_ENVIRONMENT, { openProvider: vi.fn(async () => null) });
    await expect(runProductCheckout(deps, input)).rejects.toMatchObject({
      httpStatus: 503,
      code: "product_checkout_provider_unavailable",
    });
    expect(command).not.toHaveBeenCalled();
    expect(asaas).not.toHaveBeenCalled();
  });

  it("positive control: only with every gate open does the real adapter reach the (mocked) Asaas", async () => {
    const { deps, command } = realDeps(OPEN_ENVIRONMENT);
    // The mocked provider answers 503 to the first read (reconcile by reference),
    // before any POST: the lease is released as FAILED and the caller gets a stable code.
    await expect(runProductCheckout(deps, input)).rejects.toMatchObject({
      httpStatus: 409,
      code: "product_checkout_provider_unavailable",
    });
    expect(asaas).toHaveBeenCalled();
    expect(asaas.mock.calls.every(([, init]) => (init?.method ?? "GET") === "GET")).toBe(true);
    expect(globalFetch).not.toHaveBeenCalled();
    expect(command.mock.calls.map(([action]) => action)).toEqual(["claim", "context", "failed"]);
  });

  it("the Edge requires the user JWT and checks the owner in the database before the permit", async () => {
    const source = await readFile(
      resolve(process.cwd(), "supabase/functions/eva-product-checkout/index.ts"),
      "utf8",
    );
    const config = await readFile(resolve(process.cwd(), "supabase/config.toml"), "utf8");
    expect(config).toMatch(/\[functions\.eva-product-checkout\]\s*\nverify_jwt = true/);
    expect(source.indexOf("requireUser(request)")).toBeGreaterThan(-1);
    expect(source.indexOf("requireUser(request)")).toBeLessThan(
      source.indexOf("readValidatedJson(request"),
    );
    // prepare/cancel run with the caller's JWT, never the service role.
    expect(source).toMatch(/rpc\(userClient, "eva_product_checkout_prepare"/);
    expect(source).toMatch(/rpc\(userClient, "eva_product_checkout_cancel"/);
    // The only permit is the exact empresa/MOBIPEDIDOS checkout authorization.
    expect(source).toContain(
      'isCheckoutEffectsEnabled(Deno.env.toObject(), empresaId, "MOBIPEDIDOS")',
    );
    // No direct provider call outside the injected adapters.
    expect(source).not.toMatch(/\bfetch\(/);
  });
});
