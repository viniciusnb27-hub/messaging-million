import type { AsaasPaymentPix, PatientSubscriptionInput } from "./finance-patient-subscription.ts";
import {
  type ChargeRoute,
  type ChargeRouteDecision,
  type RecordedChargeRoute,
  sameChargeRoute,
} from "./payments/charge-routing.ts";
import type {
  SubscriptionChargeInput,
  SubscriptionChargeProvider,
} from "./payments/subscription-charge-provider.ts";

/**
 * EVA product checkout (today only MOBIPEDIDOS): one monthly PIX subscription
 * in Asaas per store. It reuses the patient-plan subscription adapter and the
 * same lease rules: create once, reconcile by reference, never retry a POST
 * blindly. Creating the charge activates nothing; the paid plan is applied by
 * the inbox worker after PAYMENT_RECEIVED.
 *
 * Who receives and in which account comes from the routing layer
 * (payments/charge-routing.ts) and is recorded on the subscription before the
 * lease. This file never picks an account or a provider.
 */
export type ProductCheckoutInput = {
  product_code: "MOBIPEDIDOS";
  restaurant_id: string;
  /** Plan (COMPLETO, IA) or AI module (MOBIPEDIDOS_IA, MOBIPEDIDOS_AUDIO); the database checks the code. */
  plan_code: string;
  idempotency_key: string;
  /** Optional for an AI module: the database reuses the store's last billing customer. */
  customer?: { legal_name: string; document: string; phone: string };
};

type Row = Record<string, unknown>;

export type ProductCheckoutDependencies = {
  /** User-scoped RPC eva_product_checkout_prepare (owner role checked in the database). */
  prepare(input: ProductCheckoutInput): Promise<Row>;
  /** User-scoped RPC eva_product_checkout_cancel (never returns Asaas ids). */
  requestCancel(subscriptionKey: string): Promise<Row>;
  /** Service RPC eva_product_subscription_command for the authenticated actor. */
  command(action: string, payload: Row): Promise<Row>;
  effectsEnabled(empresaId: string): boolean;
  /** New decision of the routing layer for this seller. */
  resolveRoute(empresaId: string): Promise<ChargeRouteDecision>;
  /** Service RPC eva_product_subscription_route: null reads, a route records it unless frozen. */
  route(subscriptionKey: string, route: ChargeRoute | null): Promise<RecordedChargeRoute>;
  /**
   * Provider bound to the route's account; null when it cannot charge. With the subscription key
   * the route is already dispatched: it may only reconcile and cancel, even on a suspended account.
   */
  openProvider(
    route: ChargeRoute,
    frozenSubscriptionKey?: string,
  ): Promise<SubscriptionChargeProvider | null>;
  log(event: string, fields: Row): void;
};

export type ProductCheckoutResult = { httpStatus: number; body: Row };

export class ProductCheckoutError extends Error {
  constructor(
    readonly httpStatus: number,
    readonly code: string,
  ) {
    super(code);
    this.name = "ProductCheckoutError";
  }
}

const response = (httpStatus: number, body: Row): ProductCheckoutResult => ({
  httpStatus,
  body: { planActivated: false, blindRetryAllowed: false, externalEffects: false, ...body },
});

function providerCode(error: unknown): string | null {
  if (!error || typeof error !== "object") return null;
  const value = error as Row;
  return value.name === "AsaasPatientSubscriptionError" &&
    typeof value.code === "string" &&
    /^[a-z0-9_]{1,60}$/.test(value.code)
    ? value.code
    : null;
}

function customerOf(context: Row): PatientSubscriptionInput["customer"] {
  const customer = context.customer as Row | undefined;
  if (
    !customer ||
    typeof customer.legalName !== "string" ||
    typeof customer.document !== "string" ||
    typeof customer.phone !== "string" ||
    typeof context.externalReference !== "string" ||
    typeof context.amountCents !== "number" ||
    typeof context.dueDate !== "string"
  )
    throw new ProductCheckoutError(503, "product_checkout_context_unavailable");
  return { legalName: customer.legalName, document: customer.document, phone: customer.phone };
}

async function createdBody(
  deps: ProductCheckoutDependencies,
  subscriptionKey: string,
  provider: SubscriptionChargeProvider,
  paymentUrl: unknown,
): Promise<Row> {
  let pix: AsaasPaymentPix | null = null;
  try {
    // The charge to pay now, which after the first month is not the first one.
    const context = await deps.command("context", { subscriptionKey });
    if (typeof context.openPaymentId === "string")
      pix = await provider.readPix(context.openPaymentId);
  } catch {
    pix = null;
  }
  return { status: "CREATED", subscriptionKey, paymentUrl, pix };
}

/**
 * A dispatched charge keeps its recorded route, whatever the rule says now.
 * Otherwise the routing layer decides and the decision is recorded here,
 * before the lease; without a recorded route the database refuses the claim.
 */
async function chargeRoute(
  deps: ProductCheckoutDependencies,
  subscriptionKey: string,
  sellerEmpresaId: string,
): Promise<{ route: ChargeRoute; frozen: boolean }> {
  const recorded = await deps.route(subscriptionKey, null);
  if (recorded.frozen) {
    if (!recorded.route) throw new ProductCheckoutError(503, "product_checkout_route_unavailable");
    return { route: recorded.route, frozen: true };
  }
  const decision = await deps.resolveRoute(sellerEmpresaId);
  if (decision.kind === "refused") {
    const code =
      decision.code === "provider_unavailable"
        ? "product_checkout_provider_unavailable"
        : `product_checkout_${decision.code}`;
    throw new ProductCheckoutError(409, code);
  }
  // A receiver other than the seller needs its own exact checkout permit.
  if (!deps.effectsEnabled(decision.route.receiverEmpresaId))
    throw new ProductCheckoutError(409, "product_checkout_route_receiver_not_authorized");
  const saved = await deps.route(subscriptionKey, decision.route);
  if (!saved.route) throw new ProductCheckoutError(503, "product_checkout_route_unavailable");
  return { route: saved.route, frozen: false };
}

export async function runProductCheckout(
  deps: ProductCheckoutDependencies,
  input: ProductCheckoutInput,
): Promise<ProductCheckoutResult> {
  const prepared = await deps.prepare(input);
  const subscriptionKey = prepared.subscriptionKey;
  if (
    typeof subscriptionKey !== "string" ||
    typeof prepared.empresaId !== "string" ||
    prepared.productCode !== "MOBIPEDIDOS"
  )
    throw new ProductCheckoutError(503, "product_checkout_context_unavailable");
  // Same permit as every EVA checkout: the narrow switch plus an exact
  // empresa/product authorization. Off means a draft only, no provider call.
  if (!deps.effectsEnabled(prepared.empresaId))
    return response(200, {
      status: "DRAFT_PREPARED",
      subscriptionKey,
      paymentUrl: null,
      pix: null,
    });
  const { route, frozen } = await chargeRoute(deps, subscriptionKey, prepared.empresaId);
  const provider = await (frozen
    ? deps.openProvider(route, subscriptionKey)
    : deps.openProvider(route));
  if (!provider) throw new ProductCheckoutError(503, "product_checkout_provider_unavailable");
  // No recurrence at the provider: a one-charge "subscription" would never renew. Refused before
  // the lease, so nothing is dispatched and nothing needs reconciling.
  if (provider.supportsRecurrence === false)
    throw new ProductCheckoutError(409, "product_checkout_provider_recurrence_unsupported");

  const claim = await deps.command("claim", { subscriptionKey });
  if (claim.status === "CREATED")
    return response(200, await createdBody(deps, subscriptionKey, provider, claim.paymentUrl));
  if (claim.status === "IN_PROGRESS")
    return response(202, { status: "IN_PROGRESS", subscriptionKey, paymentUrl: null, pix: null });
  if (claim.status !== "CLAIMED" && claim.status !== "UNKNOWN")
    throw new ProductCheckoutError(503, "product_checkout_unavailable");

  const reconciling = claim.status === "UNKNOWN";
  let posted = false;
  try {
    // Two tabs can record different routes before the lease: charge only the one that stuck.
    const bound = await deps.route(subscriptionKey, null);
    if (!sameChargeRoute(bound.route, route))
      throw new ProductCheckoutError(503, "product_checkout_context_unavailable");
    const context = await deps.command("context", { subscriptionKey });
    const customer = customerOf(context);
    if (context.accountRef != null && context.accountRef !== route.accountRef)
      throw new ProductCheckoutError(503, "product_checkout_context_unavailable");
    // The owner cancelled between the lease and here: this POST never goes out.
    if (context.cancelStatus != null && context.cancelStatus !== "NONE")
      throw new ProductCheckoutError(409, "product_subscription_cancelled");
    const providerInput: SubscriptionChargeInput = {
      externalReference: context.externalReference as string,
      amountCents: context.amountCents as number,
      dueDate: context.dueDate as string,
      customer,
    };
    const receipt = reconciling
      ? await provider.reconcile({
          ...providerInput,
          subscriptionId:
            typeof context.subscriptionId === "string" ? context.subscriptionId : undefined,
        })
      : await provider.issue({ ...providerInput, storeId: input.restaurant_id });
    posted = !reconciling;
    if (!receipt) {
      await deps.command("unknown", { subscriptionKey });
      return response(202, {
        status: "UNKNOWN",
        subscriptionKey,
        paymentUrl: null,
        pix: null,
        externalEffects: posted,
      });
    }
    const firstPayment = receipt.status === "CREATED" ? receipt.payment : null;
    const finished = await deps.command("finish", {
      subscriptionKey,
      accountRef: route.accountRef,
      subscriptionId: receipt.subscriptionId,
      customerId: receipt.customerId,
      externalReference: providerInput.externalReference,
      amountCents: providerInput.amountCents,
      dueDate: providerInput.dueDate,
      cycle: "MONTHLY",
      billingType: "PIX",
      firstPayment: firstPayment && {
        paymentId: firstPayment.paymentId,
        invoiceUrl: firstPayment.invoiceUrl,
        amountCents: firstPayment.amountCents,
        dueDate: firstPayment.dueDate,
        externalReference: firstPayment.externalReference,
        customerId: firstPayment.customerId,
        subscriptionId: firstPayment.subscriptionId,
      },
    });
    if (
      finished.status !== (firstPayment ? "CREATED" : "UNKNOWN") ||
      finished.planActivated === true ||
      (firstPayment && finished.paymentUrl !== firstPayment.invoiceUrl)
    )
      throw new ProductCheckoutError(503, "product_checkout_receipt_unavailable");
    // Cancelled while the POST was in flight: the receipt is kept for the DELETE, no link goes out.
    if (finished.cancelStatus != null && finished.cancelStatus !== "NONE")
      return response(202, {
        status: "CANCELLATION_PENDING",
        subscriptionKey,
        paymentUrl: null,
        pix: null,
        externalEffects: posted,
      });
    if (!firstPayment)
      return response(202, {
        status: "UNKNOWN",
        subscriptionKey,
        paymentUrl: null,
        pix: null,
        externalEffects: posted,
      });
    return response(200, {
      status: "CREATED",
      subscriptionKey,
      paymentUrl: firstPayment.invoiceUrl,
      pix: await provider.readPix(firstPayment.paymentId),
      externalEffects: posted,
    });
  } catch (error) {
    const uncertain = reconciling || posted || provider.externalEffectPossible(error);
    const blocked = provider.providerBlocked?.(error) === true;
    // Only a stable code: never token, CPF/CNPJ, phone or provider body.
    deps.log("product_checkout_provider_failure", {
      code:
        error instanceof ProductCheckoutError
          ? error.code
          : blocked
            ? "provider_blocked"
            : (providerCode(error) ?? "unexpected"),
      external_effect_possible: uncertain,
      reconciling,
    });
    try {
      await deps.command(uncertain ? "unknown" : "failed", { subscriptionKey });
    } catch {
      // The lease stays reconciliation-only; it never authorizes another POST.
    }
    if (uncertain)
      return response(202, {
        status: "UNKNOWN",
        subscriptionKey,
        paymentUrl: null,
        pix: null,
        externalEffects: true,
      });
    if (blocked) throw new ProductCheckoutError(503, "product_checkout_provider_unavailable");
    const code = providerCode(error);
    if (code) throw new ProductCheckoutError(409, `product_checkout_provider_${code}`);
    throw error instanceof ProductCheckoutError
      ? error
      : new ProductCheckoutError(503, "product_checkout_unavailable");
  }
}

export type ProductCancelOutcome = "CANCELLED" | "UNKNOWN" | "ABSENT";
export type ProductCancelRecord = (
  outcome: ProductCancelOutcome | "BOUND",
  binding?: { subscriptionId: string; customerId: string; accountRef: string },
) => Promise<Row>;

/**
 * One attempt to close a cancellation at the provider, shared by the Edge and
 * the worker retry. An uncertain POST left no id: it is found by reference and
 * recorded before the DELETE. An uncertain DELETE may have worked, so Asaas is
 * read before repeating it: a second DELETE of a deleted subscription fails
 * and would keep it pending forever.
 */
export async function settleProductCancellation(
  provider: SubscriptionChargeProvider,
  target: Row,
  accountRef: string,
  record: ProductCancelRecord,
): Promise<{ outcome: ProductCancelOutcome; recorded: Row }> {
  const attempt = async (): Promise<ProductCancelOutcome> => {
    let subscriptionId = typeof target.subscriptionId === "string" ? target.subscriptionId : null;
    let customerId = typeof target.customerId === "string" ? target.customerId : null;
    if (!subscriptionId) {
      const receipt = await provider.reconcile({
        externalReference: target.externalReference as string,
        amountCents: target.amountCents as number,
        dueDate: target.dueDate as string,
        customer: customerOf(target),
      });
      if (!receipt) return target.absentConclusive === true ? "ABSENT" : "UNKNOWN";
      subscriptionId = receipt.subscriptionId;
      customerId = receipt.customerId;
      await record("BOUND", { subscriptionId, customerId, accountRef });
    }
    if (target.cancelStatus === "PROVIDER_UNKNOWN") {
      const state = await provider.readCancellation({
        subscriptionId,
        customerId,
        externalReference: target.externalReference as string,
      });
      if (state === "CANCELLED") return "CANCELLED";
    }
    return await provider.cancel(subscriptionId);
  };
  let outcome: ProductCancelOutcome = "UNKNOWN";
  try {
    outcome = await attempt();
  } catch {
    outcome = "UNKNOWN";
  }
  return { outcome, recorded: await record(outcome) };
}

/**
 * The owner cancels: the database moves the store back to FREE at once; the
 * Asaas DELETE runs only under the same checkout permit. An attempt that does
 * not close stays pending and blocks a new subscription until the worker
 * closes it. The DELETE goes to the account recorded on the charge, even after
 * a route change or a suspension.
 */
export async function runProductCheckoutCancel(
  deps: ProductCheckoutDependencies,
  subscriptionKey: string,
): Promise<ProductCheckoutResult> {
  const cancelled = await deps.requestCancel(subscriptionKey);
  const base = {
    status: cancelled.status,
    subscriptionKey,
    cancelStatus: cancelled.cancelStatus,
    appliedPlanCode: cancelled.appliedPlanCode ?? null,
  };
  if (
    cancelled.providerCancellationPending !== true ||
    typeof cancelled.empresaId !== "string" ||
    !deps.effectsEnabled(cancelled.empresaId)
  )
    return response(200, {
      ...base,
      providerCancellationPending: cancelled.providerCancellationPending === true,
    });
  const pending = response(200, { ...base, providerCancellationPending: true });
  // The Asaas ids come from a service-only command, never from the browser RPC.
  let route: ChargeRoute | null;
  let provider: SubscriptionChargeProvider | null;
  let target: Row;
  try {
    route = (await deps.route(subscriptionKey, null)).route;
    provider = route && (await deps.openProvider(route, subscriptionKey));
    if (!route || !provider) return pending;
    target = await deps.command("cancel_context", { subscriptionKey });
  } catch {
    return pending;
  }
  if (target.accountRef != null && target.accountRef !== route.accountRef) return pending;
  const { outcome, recorded } = await settleProductCancellation(
    provider,
    target,
    route.accountRef,
    (result, binding) =>
      deps.command("cancelled", { subscriptionKey, outcome: result, ...binding }),
  );
  return response(200, {
    ...base,
    status: recorded.status,
    cancelStatus: recorded.cancelStatus,
    providerCancellationPending: outcome === "UNKNOWN",
    externalEffects: true,
  });
}

export type ProductPlanChangeDependencies = Pick<
  ProductCheckoutDependencies,
  "effectsEnabled" | "route" | "openProvider"
> & {
  /** User-scoped RPC eva_product_checkout_change_plan (owner role checked in the database). */
  requestChange(subscriptionKey: string, planCode: string): Promise<Row>;
  /** Service RPC eva_product_subscription_plan_change_target. */
  target(subscriptionKey: string): Promise<Row>;
  /** Service RPC eva_product_subscription_plan_change_settle. */
  settle(subscriptionKey: string, outcome: "UPDATED" | "UNKNOWN"): Promise<Row>;
};

/**
 * The owner schedules a plan change: it starts with the next charge, no
 * proration. The database refuses it unless the subscription is paid up. The
 * provider value changes only under the checkout permit, on the account
 * recorded on the charge. The plan itself changes when the new value is paid.
 */
export async function runProductPlanChange(
  deps: ProductPlanChangeDependencies,
  subscriptionKey: string,
  planCode: string,
): Promise<ProductCheckoutResult> {
  const requested = await deps.requestChange(subscriptionKey, planCode);
  const body = (status: string, pendingPlanCode: unknown, externalEffects: boolean) => ({
    httpStatus: 200,
    body: { status, pendingPlanCode: pendingPlanCode ?? null, externalEffects },
  });
  if (requested.planChangeStatus === "NONE") return body("SCHEDULED", null, false);
  if (requested.planChangeStatus === "PROVIDER_UPDATED")
    return body("SCHEDULED", requested.pendingPlanCode, false);
  if (typeof requested.empresaId !== "string" || !deps.effectsEnabled(requested.empresaId))
    return body("PENDING_PROVIDER", requested.pendingPlanCode, false);
  let outcome: "UPDATED" | "UNKNOWN" = "UNKNOWN";
  try {
    const route = (await deps.route(subscriptionKey, null)).route;
    const provider = route && (await deps.openProvider(route, subscriptionKey));
    if (!route || !provider) return body("PENDING_PROVIDER", requested.pendingPlanCode, false);
    const target = await deps.target(subscriptionKey);
    if (
      typeof target.subscriptionId !== "string" ||
      typeof target.externalReference !== "string" ||
      typeof target.pendingAmountCents !== "number" ||
      target.accountRef !== route.accountRef
    )
      return body("PENDING_PROVIDER", requested.pendingPlanCode, false);
    outcome = await provider.updateValue({
      subscriptionId: target.subscriptionId,
      customerId: typeof target.customerId === "string" ? target.customerId : null,
      externalReference: target.externalReference,
      amountCents: target.pendingAmountCents,
    });
  } catch {
    outcome = "UNKNOWN";
  }
  await deps.settle(subscriptionKey, outcome);
  return body(
    outcome === "UPDATED" ? "SCHEDULED" : "PENDING_PROVIDER",
    requested.pendingPlanCode,
    true,
  );
}
