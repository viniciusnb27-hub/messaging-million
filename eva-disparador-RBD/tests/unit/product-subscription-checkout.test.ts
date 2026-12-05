import { readFile } from "node:fs/promises";
import { resolve } from "node:path";
import { describe, expect, it, vi } from "vitest";
import {
  type ProductCheckoutDependencies,
  type ProductCheckoutInput,
  runProductCheckout,
  runProductCheckoutCancel,
} from "../../supabase/functions/_shared/product-subscription-checkout.ts";
import { AsaasPatientSubscriptionError } from "../../supabase/functions/_shared/finance-patient-subscription.ts";
import type { ChargeRoute } from "../../supabase/functions/_shared/payments/charge-routing.ts";
import type { SubscriptionChargeProvider } from "../../supabase/functions/_shared/payments/subscription-charge-provider.ts";

const EMPRESA = "8669ed16-61bf-41e1-a95a-35d27ea2972e";
const KEY = "b6800000-0000-4000-8000-0000000000aa";
const input: ProductCheckoutInput = {
  product_code: "MOBIPEDIDOS",
  restaurant_id: "b6200000-0000-4000-8000-000000000001",
  plan_code: "COMPLETO",
  idempotency_key: "b6800000-0000-4000-8000-000000000001",
  customer: { legal_name: "Loja Sintetica Ltda", document: "12345678000190", phone: "11987654321" },
};
const context = {
  subscriptionKey: KEY,
  externalReference: "EVA-MP-" + "a".repeat(32),
  amountCents: 9990,
  dueDate: "2026-10-23",
  accountRef: null,
  subscriptionId: null,
  customer: { legalName: "Loja Sintetica Ltda", document: "12345678000190", phone: "11987654321" },
};
const created = {
  status: "CREATED" as const,
  subscriptionId: "sub_1",
  customerId: "cus_1",
  payment: {
    paymentId: "pay_1",
    invoiceUrl: "https://www.asaas.com/i/pay1",
    amountCents: 9990,
    dueDate: "2026-10-23",
    externalReference: context.externalReference,
    customerId: "cus_1",
    subscriptionId: "sub_1",
  },
};

const route: ChargeRoute = {
  kind: "default_account",
  reason: "flag_off",
  receiverEmpresaId: EMPRESA,
  gateway: "asaas",
  environment: "production",
  billingAccountId: null,
  accountRef: "acc-eva",
  ruleId: null,
};

function deps(
  overrides: Partial<ProductCheckoutDependencies> = {},
  claimStatus = "CLAIMED",
  providerOverrides: Partial<SubscriptionChargeProvider> = {},
) {
  const command = vi.fn(async (action: string, payload: Record<string, unknown>) => {
    if (action === "claim") return { status: claimStatus, paymentUrl: created.payment.invoiceUrl };
    if (action === "context") return { ...context, openPaymentId: "pay_1" };
    if (action === "finish")
      return payload.firstPayment
        ? { status: "CREATED", paymentUrl: created.payment.invoiceUrl, planActivated: false }
        : { status: "UNKNOWN", planActivated: false };
    if (action === "cancel_context")
      return { cancelStatus: "REQUESTED", subscriptionId: "sub_1", accountRef: "acc-eva" };
    if (action === "cancelled")
      return {
        status: payload.outcome === "CANCELLED" ? "CANCELLED" : "CREATED",
        cancelStatus: "PROVIDER_CANCELLED",
      };
    return { recorded: true };
  });
  const provider = {
    issue: vi.fn(async () => created),
    reconcile: vi.fn(async () => created),
    readPix: vi.fn(async () => null),
    cancel: vi.fn(async () => "CANCELLED" as const),
    readCancellation: vi.fn(async () => "ACTIVE" as const),
    externalEffectPossible: vi.fn(() => false),
    ...providerOverrides,
  };
  const value: ProductCheckoutDependencies = {
    prepare: vi.fn(async () => ({
      subscriptionKey: KEY,
      empresaId: EMPRESA,
      productCode: "MOBIPEDIDOS",
      status: "DRAFT",
    })),
    requestCancel: vi.fn(async () => ({
      status: "CREATED",
      cancelStatus: "REQUESTED",
      appliedPlanCode: "FREE",
      providerCancellationPending: true,
      empresaId: EMPRESA,
    })),
    command,
    effectsEnabled: vi.fn(() => true),
    resolveRoute: vi.fn(async () => ({ kind: "routed" as const, route })),
    route: vi.fn(async () => ({ frozen: false, route })),
    openProvider: vi.fn(async () => provider),
    log: vi.fn(),
    ...overrides,
  };
  return { value, command, provider };
}

describe("MobiPedidos product checkout", () => {
  it("only prepares a draft when the checkout permit is off: no token, no provider call", async () => {
    const { value } = deps({ effectsEnabled: vi.fn(() => false) });
    const result = await runProductCheckout(value, input);
    expect(result).toMatchObject({
      httpStatus: 200,
      body: { status: "DRAFT_PREPARED", externalEffects: false },
    });
    expect(value.resolveRoute).not.toHaveBeenCalled();
    expect(value.openProvider).not.toHaveBeenCalled();
    expect(value.command).not.toHaveBeenCalled();
  });

  it("checks the permit for the seller empresa and MOBIPEDIDOS only", async () => {
    const { value } = deps({ effectsEnabled: vi.fn(() => false) });
    await runProductCheckout(value, input);
    expect(value.effectsEnabled).toHaveBeenCalledWith(EMPRESA);
  });

  it("creates the monthly PIX subscription once and records the exact receipt without activating the plan", async () => {
    const { value, command, provider } = deps();
    const result = await runProductCheckout(value, input);
    expect(result.httpStatus).toBe(200);
    expect(result.body).toMatchObject({
      status: "CREATED",
      paymentUrl: "https://www.asaas.com/i/pay1",
      planActivated: false,
      blindRetryAllowed: false,
      externalEffects: true,
    });
    expect(provider.issue).toHaveBeenCalledTimes(1);
    expect(provider.issue).toHaveBeenCalledWith({
      externalReference: context.externalReference,
      amountCents: 9990,
      dueDate: "2026-10-23",
      customer: context.customer,
      storeId: input.restaurant_id,
    });
    expect(provider.reconcile).not.toHaveBeenCalled();
    const finish = command.mock.calls.find(([action]) => action === "finish")?.[1];
    expect(finish).toMatchObject({
      subscriptionKey: KEY,
      accountRef: "acc-eva",
      subscriptionId: "sub_1",
      cycle: "MONTHLY",
      billingType: "PIX",
      firstPayment: { paymentId: "pay_1", invoiceUrl: "https://www.asaas.com/i/pay1" },
    });
  });

  it("reconciles an UNKNOWN lease by reference and never POSTs again", async () => {
    const { value, provider } = deps({}, "UNKNOWN");
    const result = await runProductCheckout(value, input);
    expect(result.body.status).toBe("CREATED");
    expect(provider.reconcile).toHaveBeenCalledTimes(1);
    expect(provider.issue).not.toHaveBeenCalled();
  });

  it("answers an in-progress lease without touching Asaas", async () => {
    const { value, provider } = deps({}, "IN_PROGRESS");
    const result = await runProductCheckout(value, input);
    expect(result).toMatchObject({ httpStatus: 202, body: { status: "IN_PROGRESS" } });
    expect(provider.issue).not.toHaveBeenCalled();
    expect(provider.reconcile).not.toHaveBeenCalled();
  });

  it("replays an already created charge with its payment link", async () => {
    const { value, provider } = deps({}, "CREATED");
    const result = await runProductCheckout(value, input);
    expect(result.body).toMatchObject({
      status: "CREATED",
      paymentUrl: "https://www.asaas.com/i/pay1",
    });
    expect(provider.readPix).toHaveBeenCalledWith("pay_1");
    expect(provider.issue).not.toHaveBeenCalled();
  });

  it("replays a renewal with the link and the PIX of the open period, not the first charge", async () => {
    const renewal = "https://www.asaas.com/i/pay2";
    const { value, provider } = deps({
      command: vi.fn(async (action: string) =>
        action === "claim"
          ? { status: "CREATED", paymentUrl: renewal }
          : { ...context, firstPaymentId: "pay_1", openPaymentId: "pay_2" },
      ),
    });
    const result = await runProductCheckout(value, input);
    expect(result.body).toMatchObject({ status: "CREATED", paymentUrl: renewal });
    expect(provider.readPix).toHaveBeenCalledWith("pay_2");
    expect(provider.readPix).not.toHaveBeenCalledWith("pay_1");
  });

  it("with every period paid there is no PIX to show", async () => {
    const { value, provider } = deps({
      command: vi.fn(async (action: string) =>
        action === "claim" ? { status: "CREATED", paymentUrl: null } : { ...context },
      ),
    });
    const result = await runProductCheckout(value, input);
    expect(result.body).toMatchObject({ status: "CREATED", paymentUrl: null, pix: null });
    expect(provider.readPix).not.toHaveBeenCalled();
  });

  it("tells the store's lock which store the customer belongs to", async () => {
    const { value, provider } = deps();
    await runProductCheckout(value, input);
    expect(provider.issue).toHaveBeenCalledWith(
      expect.objectContaining({ storeId: input.restaurant_id }),
    );
  });

  it("never POSTs when the owner cancelled right after the lease", async () => {
    const base = deps();
    const command = vi.fn(async (action: string, payload: Record<string, unknown>) =>
      action === "context"
        ? { ...context, cancelStatus: "REQUESTED" }
        : base.command(action, payload),
    );
    const { value, provider } = deps({ command });
    await expect(runProductCheckout(value, input)).rejects.toMatchObject({
      code: "product_subscription_cancelled",
    });
    expect(provider.issue).not.toHaveBeenCalled();
    expect(command).toHaveBeenCalledWith("failed", { subscriptionKey: KEY });
  });

  it("keeps the receipt but sends no link when the cancel lands while the POST is in flight", async () => {
    const base = deps();
    const command = vi.fn(async (action: string, payload: Record<string, unknown>) =>
      action === "finish"
        ? { ...(await base.command(action, payload)), cancelStatus: "REQUESTED" }
        : base.command(action, payload),
    );
    const { value, provider } = deps({ command });
    const result = await runProductCheckout(value, input);
    expect(result).toMatchObject({
      httpStatus: 202,
      body: { status: "CANCELLATION_PENDING", paymentUrl: null, pix: null, externalEffects: true },
    });
    expect(provider.readPix).not.toHaveBeenCalled();
  });

  it("reconciles a frozen route with the frozen credential", async () => {
    const { value } = deps({ route: vi.fn(async () => ({ frozen: true, route })) }, "UNKNOWN");
    await runProductCheckout(value, input);
    expect(value.openProvider).toHaveBeenCalledWith(route, KEY);
  });

  it("marks FAILED only when nothing reached Asaas", async () => {
    const { value, command } = deps({}, "CLAIMED", {
      issue: vi.fn(async () => {
        throw new AsaasPatientSubscriptionError("rejected", false);
      }),
    });
    await expect(runProductCheckout(value, input)).rejects.toMatchObject({
      httpStatus: 409,
      code: "product_checkout_provider_rejected",
    });
    expect(command.mock.calls.map(([action]) => action)).toContain("failed");
    expect(command.mock.calls.map(([action]) => action)).not.toContain("unknown");
  });

  it("keeps a possibly created subscription as UNKNOWN (reconciliation only)", async () => {
    const error = new AsaasPatientSubscriptionError("post_outcome_unknown", true);
    const { value, command } = deps({}, "CLAIMED", {
      issue: vi.fn(async () => {
        throw error;
      }),
      externalEffectPossible: vi.fn((value: unknown) => value === error),
    });
    const result = await runProductCheckout(value, input);
    expect(result).toMatchObject({
      httpStatus: 202,
      body: { status: "UNKNOWN", externalEffects: true },
    });
    expect(command.mock.calls.map(([action]) => action)).toContain("unknown");
    expect(command.mock.calls.map(([action]) => action)).not.toContain("failed");
  });

  it("logs only a stable code, never the customer document or token", async () => {
    const log = vi.fn();
    const { value } = deps({ log }, "CLAIMED", {
      issue: vi.fn(async () => {
        throw new AsaasPatientSubscriptionError("rejected", false);
      }),
    });
    await expect(runProductCheckout(value, input)).rejects.toBeTruthy();
    const logged = JSON.stringify(log.mock.calls);
    expect(logged).toContain("rejected");
    expect(logged).not.toContain("12345678000190");
    expect(logged).not.toContain("token");
  });

  it("refuses a context bound to another Asaas account", async () => {
    const { value, provider } = deps({
      command: vi.fn(async (action: string) =>
        action === "claim"
          ? { status: "CLAIMED" }
          : action === "context"
            ? { ...context, accountRef: "acc-other" }
            : { recorded: true },
      ),
    });
    await expect(runProductCheckout(value, input)).rejects.toMatchObject({ httpStatus: 503 });
    expect(provider.issue).not.toHaveBeenCalled();
  });
});

describe("MobiPedidos product cancellation", () => {
  it("deletes the Asaas subscription under the permit and records the outcome", async () => {
    const { value, command, provider } = deps();
    const result = await runProductCheckoutCancel(value, KEY);
    expect(provider.cancel).toHaveBeenCalledWith("sub_1");
    expect(command).toHaveBeenCalledWith("cancelled", {
      subscriptionKey: KEY,
      outcome: "CANCELLED",
    });
    expect(result.body).toMatchObject({ status: "CANCELLED", providerCancellationPending: false });
  });

  it("reads the Asaas ids only from the service command, after the permit", async () => {
    const { value, command } = deps();
    await runProductCheckoutCancel(value, KEY);
    expect(command.mock.calls.map(([action]) => action)).toEqual(["cancel_context", "cancelled"]);
  });

  it("never deletes a subscription bound to another Asaas account", async () => {
    const { value, command, provider } = deps({
      route: vi.fn(async () => ({ frozen: true, route: { ...route, accountRef: "acc-x" } })),
    });
    const result = await runProductCheckoutCancel(value, KEY);
    expect(provider.cancel).not.toHaveBeenCalled();
    expect(command).not.toHaveBeenCalledWith("cancelled", expect.anything());
    expect(result.body).toMatchObject({
      providerCancellationPending: true,
      externalEffects: false,
    });
  });

  it("keeps the cancellation pending when the service command is unavailable", async () => {
    const command = vi.fn(async () => {
      throw new Error("down");
    });
    const { value, provider } = deps({ command });
    const result = await runProductCheckoutCancel(value, KEY);
    expect(provider.cancel).not.toHaveBeenCalled();
    expect(result.body).toMatchObject({
      providerCancellationPending: true,
      externalEffects: false,
    });
  });

  it("records an ambiguous DELETE as UNKNOWN for the next request", async () => {
    const { value, command } = deps({}, "CLAIMED", {
      cancel: vi.fn(async () => {
        throw new Error("asaas_subscription_cancel_unavailable");
      }),
    });
    const result = await runProductCheckoutCancel(value, KEY);
    expect(command).toHaveBeenCalledWith("cancelled", { subscriptionKey: KEY, outcome: "UNKNOWN" });
    expect(result.body.providerCancellationPending).toBe(true);
  });

  describe("without the Asaas id (uncertain POST)", () => {
    const pendingTarget = {
      ...context,
      cancelStatus: "REQUESTED",
      subscriptionId: null,
      customerId: null,
      accountRef: null,
      absentConclusive: false,
    };
    const withTarget = (
      target: Record<string, unknown>,
      providerOverrides: Partial<SubscriptionChargeProvider> = {},
    ) => {
      const base = deps();
      const command = vi.fn(async (action: string, payload: Record<string, unknown>) =>
        action === "cancel_context" ? target : base.command(action, payload),
      );
      return { ...deps({ command }, "CLAIMED", providerOverrides), command };
    };

    it("finds the subscription by reference, records the id and only then deletes it", async () => {
      const { value, command, provider } = withTarget(pendingTarget);
      const result = await runProductCheckoutCancel(value, KEY);
      expect(provider.reconcile).toHaveBeenCalledWith(
        expect.objectContaining({ externalReference: context.externalReference }),
      );
      expect(provider.issue).not.toHaveBeenCalled();
      expect(provider.cancel).toHaveBeenCalledWith("sub_1");
      expect(command.mock.calls.map(([action, payload]) => [action, payload.outcome])).toEqual([
        ["cancel_context", undefined],
        ["cancelled", "BOUND"],
        ["cancelled", "CANCELLED"],
      ]);
      expect(command).toHaveBeenCalledWith("cancelled", {
        subscriptionKey: KEY,
        outcome: "BOUND",
        subscriptionId: "sub_1",
        customerId: "cus_1",
        accountRef: "acc-eva",
      });
      expect(result.body).toMatchObject({ providerCancellationPending: false });
    });

    it("works after the due date, when the reconcile only knows the subscription", async () => {
      const { value, provider } = withTarget(pendingTarget, {
        reconcile: vi.fn(async () => ({
          status: "UNKNOWN" as const,
          subscriptionId: "sub_1",
          customerId: "cus_1",
          payment: null,
        })),
      });
      await runProductCheckoutCancel(value, KEY);
      expect(provider.cancel).toHaveBeenCalledWith("sub_1");
    });

    it("keeps it pending while the POST may still appear", async () => {
      const { value, command, provider } = withTarget(pendingTarget, {
        reconcile: vi.fn(async () => null),
      });
      const result = await runProductCheckoutCancel(value, KEY);
      expect(provider.cancel).not.toHaveBeenCalled();
      expect(command).toHaveBeenCalledWith("cancelled", {
        subscriptionKey: KEY,
        outcome: "UNKNOWN",
      });
      expect(result.body.providerCancellationPending).toBe(true);
    });

    it("closes it as ABSENT once the POST can no longer appear", async () => {
      const { value, command, provider } = withTarget(
        { ...pendingTarget, absentConclusive: true },
        { reconcile: vi.fn(async () => null) },
      );
      const result = await runProductCheckoutCancel(value, KEY);
      expect(provider.cancel).not.toHaveBeenCalled();
      expect(command).toHaveBeenCalledWith("cancelled", {
        subscriptionKey: KEY,
        outcome: "ABSENT",
      });
      expect(result.body.providerCancellationPending).toBe(false);
    });

    it("a failed reconcile never becomes ABSENT", async () => {
      const { value, command } = withTarget(
        { ...pendingTarget, absentConclusive: true },
        {
          reconcile: vi.fn(async () => {
            throw new Error("down");
          }),
        },
      );
      await runProductCheckoutCancel(value, KEY);
      expect(command).toHaveBeenCalledWith("cancelled", {
        subscriptionKey: KEY,
        outcome: "UNKNOWN",
      });
    });
  });

  describe("after an uncertain DELETE", () => {
    const uncertain = {
      ...context,
      cancelStatus: "PROVIDER_UNKNOWN",
      subscriptionId: "sub_1",
      customerId: "cus_1",
      accountRef: "acc-eva",
    };
    const repeat = (providerOverrides: Partial<SubscriptionChargeProvider>) => {
      const base = deps();
      const command = vi.fn(async (action: string, payload: Record<string, unknown>) =>
        action === "cancel_context" ? uncertain : base.command(action, payload),
      );
      return { ...deps({ command }, "CLAIMED", providerOverrides), command };
    };

    it("reads Asaas first: the first DELETE worked, so no second one", async () => {
      const { value, command, provider } = repeat({
        readCancellation: vi.fn(async () => "CANCELLED" as const),
      });
      await runProductCheckoutCancel(value, KEY);
      expect(provider.readCancellation).toHaveBeenCalledWith({
        subscriptionId: "sub_1",
        customerId: "cus_1",
        externalReference: context.externalReference,
      });
      expect(provider.cancel).not.toHaveBeenCalled();
      expect(command).toHaveBeenCalledWith("cancelled", {
        subscriptionKey: KEY,
        outcome: "CANCELLED",
      });
    });

    it("repeats the DELETE only when Asaas still shows it active", async () => {
      const { value, provider } = repeat({});
      await runProductCheckoutCancel(value, KEY);
      expect(provider.cancel).toHaveBeenCalledWith("sub_1");
    });

    it("stays pending when Asaas cannot be read", async () => {
      const { value, command, provider } = repeat({
        readCancellation: vi.fn(async () => {
          throw new Error("down");
        }),
      });
      await runProductCheckoutCancel(value, KEY);
      expect(provider.cancel).not.toHaveBeenCalled();
      expect(command).toHaveBeenCalledWith("cancelled", {
        subscriptionKey: KEY,
        outcome: "UNKNOWN",
      });
    });
  });

  it("opens the provider of a cancellation with the frozen credential", async () => {
    const { value } = deps();
    await runProductCheckoutCancel(value, KEY);
    expect(value.openProvider).toHaveBeenCalledWith(route, KEY);
  });

  it("leaves the provider untouched when the permit is off (store is already FREE)", async () => {
    const { value, command, provider } = deps({ effectsEnabled: vi.fn(() => false) });
    const result = await runProductCheckoutCancel(value, KEY);
    expect(provider.cancel).not.toHaveBeenCalled();
    expect(command).not.toHaveBeenCalled();
    expect(result.body).toMatchObject({
      appliedPlanCode: "FREE",
      providerCancellationPending: true,
    });
  });
});

describe("eva-product-checkout Edge wiring", () => {
  it("reuses the checkout permit and goes through the routing layer", async () => {
    const source = await readFile(
      resolve(process.cwd(), "supabase/functions/eva-product-checkout/index.ts"),
      "utf8",
    );
    expect(source).toContain(
      'isCheckoutEffectsEnabled(Deno.env.toObject(), empresaId, "MOBIPEDIDOS")',
    );
    expect(source).toContain("resolveChargeRoute");
    expect(source).toContain("openSubscriptionChargeProvider");
    expect(source).toContain('"eva_payment_route_inputs"');
    expect(source).toContain('"eva_product_subscription_route"');
    expect(source).toContain("resolveSingleProductionAsaasConnection");
    expect(source).not.toContain("issueAsaasPatientSubscription");
    expect(source).not.toContain("asaasRuntimeToken");
    expect(source).toContain('"eva_product_checkout_prepare"');
    expect(source).toContain('"eva_product_subscription_command"');
    expect(source).not.toContain("mobipedidos_apply_plan");
    const config = await readFile(resolve(process.cwd(), "supabase/config.toml"), "utf8");
    expect(config).toMatch(/\[functions\.eva-product-checkout\]\nverify_jwt = true/);
  });
});
