/**
 * MobiPedidos AI modules billing (Trem 2): status, free trial, subscribe and cancel for the
 * independent add-ons MOBIPEDIDOS_IA and MOBIPEDIDOS_AUDIO.
 *
 * Pure logic, no Deno and no Supabase: index.ts injects the database calls and the existing
 * product checkout runner (_shared/product-subscription-checkout.ts). Prices, trial length and
 * requirements come from the catalog through the database; nothing here knows a price.
 */
export const MODULE_CODES = ["MOBIPEDIDOS_IA", "MOBIPEDIDOS_AUDIO"] as const;
export type ModuleCode = (typeof MODULE_CODES)[number];
export type BillingRoute = "status" | "trial" | "subscribe" | "cancel";
export type ModuleState = "none" | "trial" | "active" | "past_due" | "cancelled";

type Row = Record<string, unknown>;

export type Customer = { legal_name: string; document: string; phone: string };
export type SubscribeInput = {
  restaurant_id: string;
  module_code: ModuleCode;
  idempotency_key: string;
  customer?: Customer;
};

export type BillingResult = { httpStatus: number; body: Row };

export type BillingDependencies = {
  /** EVA_PEDIDOS_AI_BILLING_ENABLED. Off answers 503 for trial and subscribe; status and cancel stay open. */
  enabled: boolean;
  /** User RPC eva_mobipedidos_ai_modules_status (owner, admin or manager). */
  status(restaurantId: string): Promise<Row>;
  /** User RPC eva_mobipedidos_ai_module_trial_start. */
  trial(restaurantId: string, moduleCode: ModuleCode): Promise<Row>;
  /** Existing product checkout runner over eva_mobipedidos_ai_module_prepare. */
  subscribe(input: SubscribeInput): Promise<BillingResult>;
  /** User RPC eva_mobipedidos_ai_module_cancel: ends trials, returns the open subscription keys. */
  cancelModule(restaurantId: string, moduleCode: ModuleCode): Promise<Row>;
  /** Existing product checkout cancel runner (eva_product_checkout_cancel + Asaas DELETE). */
  cancelSubscription(subscriptionKey: string): Promise<BillingResult>;
  newIdempotencyKey(): string;
};

export class BillingError extends Error {
  constructor(
    readonly httpStatus: number,
    readonly code: string,
  ) {
    super(code);
    this.name = "BillingError";
  }
}

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const STATES: readonly ModuleState[] = ["none", "trial", "active", "past_due", "cancelled"];

export function routeOf(pathname: string): BillingRoute | null {
  const last = pathname.replace(/\/+$/, "").split("/").pop() ?? "";
  return last === "status" || last === "trial" || last === "subscribe" || last === "cancel"
    ? last
    : null;
}

function isRow(value: unknown): value is Row {
  return typeof value === "object" && value !== null && !Array.isArray(value);
}

function restaurantIdOf(value: unknown): string {
  if (typeof value !== "string" || !UUID.test(value))
    throw new BillingError(400, "pedidos_ai_billing_invalid_input");
  return value.toLowerCase();
}

function moduleCodeOf(value: unknown): ModuleCode {
  if (typeof value !== "string" || !(MODULE_CODES as readonly string[]).includes(value))
    throw new BillingError(400, "pedidos_ai_billing_invalid_input");
  return value as ModuleCode;
}

function customerOf(value: unknown): Customer | undefined {
  if (value === undefined) return undefined;
  if (!isRow(value)) throw new BillingError(400, "pedidos_ai_billing_invalid_input");
  const { legal_name, document, phone } = value;
  if (
    typeof legal_name !== "string" ||
    legal_name.trim().length < 3 ||
    legal_name.trim().length > 180 ||
    typeof document !== "string" ||
    !/^(?:\d{11}|\d{14})$/.test(document) ||
    typeof phone !== "string" ||
    !/^\d{10,13}$/.test(phone) ||
    Object.keys(value).length !== 3
  )
    throw new BillingError(400, "pedidos_ai_billing_invalid_input");
  return { legal_name: legal_name.trim(), document, phone };
}

function onlyKeys(body: Row, allowed: readonly string[]): void {
  if (Object.keys(body).some((key) => !allowed.includes(key)))
    throw new BillingError(400, "pedidos_ai_billing_invalid_input");
}

function text(value: unknown): string | null {
  return typeof value === "string" && value.length > 0 ? value : null;
}

function cents(value: unknown): number | null {
  return typeof value === "number" && Number.isInteger(value) && value >= 0 ? value : null;
}

/** Contract shape of one module; extra fields help the screen and never carry provider ids. */
export function moduleView(value: unknown): Row | null {
  if (!isRow(value) || typeof value.code !== "string") return null;
  const state = STATES.includes(value.state as ModuleState) ? (value.state as ModuleState) : "none";
  return {
    code: value.code,
    name: text(value.name) ?? value.code,
    price_cents: cents(value.price_cents),
    price_approved: value.price_approved === true,
    state,
    trial_ends_at: text(value.trial_ends_at),
    trial_used: value.trial_used === true,
    trial_days: cents(value.trial_days),
    next_due_at: text(value.next_due_at),
    requires: Array.isArray(value.requires)
      ? value.requires.filter((code): code is string => typeof code === "string")
      : [],
    payment_pending: value.payment_pending === true,
    payment_url: text(value.payment_url),
  };
}

export function statusView(value: Row): Row {
  const modules = Array.isArray(value.modules) ? value.modules : [];
  return {
    enabled: value.enabled === true,
    sellable: value.sellable === true,
    can_manage: value.can_manage === true,
    modules: modules.map(moduleView).filter((module): module is Row => module !== null),
  };
}

export type BillingRequest = {
  method: string;
  route: BillingRoute | null;
  /** restaurant_id from the query string (GET /status). */
  queryRestaurantId: string | null;
  /** Parsed JSON body for POST routes. */
  body: unknown;
};

export async function handleBilling(
  deps: BillingDependencies,
  request: BillingRequest,
): Promise<BillingResult> {
  if (!request.route) throw new BillingError(404, "pedidos_ai_billing_route_not_found");

  if (request.route === "status") {
    if (request.method !== "GET") throw new BillingError(405, "method_not_allowed");
    const restaurantId = restaurantIdOf(request.queryRestaurantId);
    return { httpStatus: 200, body: statusView(await deps.status(restaurantId)) };
  }

  if (request.method !== "POST") throw new BillingError(405, "method_not_allowed");
  if (!isRow(request.body)) throw new BillingError(400, "pedidos_ai_billing_invalid_input");
  const body = request.body;
  const restaurantId = restaurantIdOf(body.restaurant_id);
  const moduleCode = moduleCodeOf(body.module_code);

  // Flag desligada bloqueia só o que vende (trial e subscribe). Status e cancelamento seguem
  // sempre abertos: quem já assinou nunca fica sem como cancelar.
  if ((request.route === "trial" || request.route === "subscribe") && !deps.enabled)
    throw new BillingError(503, "pedidos_ai_billing_disabled");

  if (request.route === "trial") {
    onlyKeys(body, ["restaurant_id", "module_code"]);
    const module = moduleView(await deps.trial(restaurantId, moduleCode));
    return { httpStatus: 200, body: { module } };
  }

  if (request.route === "subscribe") {
    onlyKeys(body, ["restaurant_id", "module_code", "idempotency_key", "customer"]);
    if (
      body.idempotency_key !== undefined &&
      (typeof body.idempotency_key !== "string" || !UUID.test(body.idempotency_key))
    )
      throw new BillingError(400, "pedidos_ai_billing_invalid_input");
    const customer = customerOf(body.customer);
    const result = await deps.subscribe({
      restaurant_id: restaurantId,
      module_code: moduleCode,
      idempotency_key:
        typeof body.idempotency_key === "string"
          ? body.idempotency_key.toLowerCase()
          : deps.newIdempotencyKey(),
      ...(customer ? { customer } : {}),
    });
    return {
      httpStatus: result.httpStatus,
      body: {
        status: text(result.body.status) ?? "UNKNOWN",
        subscription_key: text(result.body.subscriptionKey),
        // Null while effects are off (draft only) or the provider is still answering.
        checkout_url: text(result.body.paymentUrl),
        pix: isRow(result.body.pix) ? result.body.pix : null,
      },
    };
  }

  onlyKeys(body, ["restaurant_id", "module_code"]);
  const cancelled = await deps.cancelModule(restaurantId, moduleCode);
  const keys = Array.isArray(cancelled.subscription_keys)
    ? cancelled.subscription_keys.filter(
        (key): key is string => typeof key === "string" && UUID.test(key),
      )
    : [];
  const subscriptions: Row[] = [];
  for (const key of keys) {
    const result = await deps.cancelSubscription(key);
    subscriptions.push({
      subscription_key: key,
      status: text(result.body.status),
      provider_cancellation_pending: result.body.providerCancellationPending === true,
    });
  }
  return {
    httpStatus: 200,
    body: {
      modules: Array.isArray(cancelled.modules) ? cancelled.modules : [moduleCode],
      trials_ended: cents(cancelled.trials_ended) ?? 0,
      subscriptions,
    },
  };
}

// Stable database refusals the screen can explain; anything else is generic.
const DATABASE_CODE =
  /^(?:pedidos_ai_billing_[a-z_]{3,60}|product_checkout_[a-z_]{3,60}|product_subscription_[a-z_]{3,60}|MP-[A-Z]{2,20}-\d{3}-[A-Z_]{2,40})$/;

export function databaseError(error: unknown): BillingError {
  const message = isRow(error) ? error.message : null;
  if (typeof message !== "string" || !DATABASE_CODE.test(message))
    return new BillingError(409, "pedidos_ai_billing_not_available");
  const forbidden = /(?:-403-|access_denied)/.test(message);
  return new BillingError(forbidden ? 403 : 409, message);
}
