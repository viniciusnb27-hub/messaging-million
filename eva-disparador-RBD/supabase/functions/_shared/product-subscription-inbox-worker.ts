import type { AsaasInboxWorkerService } from "./asaas-payment-inbox-worker.ts";
import { type ChargeRoute, parseRecordedChargeRoute } from "./payments/charge-routing.ts";
import type { SubscriptionChargeProvider } from "./payments/subscription-charge-provider.ts";
import { settleProductCancellation } from "./product-subscription-checkout.ts";

/**
 * MobiPedidos subscriptions read the same Asaas inbox as Finance V11. The
 * scope comes only from the server environment and must match the singleton
 * production connection; absent means off. The database checks that the
 * product is MOBIPEDIDOS and applies the paid plan only after PAYMENT_RECEIVED.
 */
export type ProductInboxScope = { empresaId: string; productId: string; accountRef: string };

export type ProductInboxReceipt = {
  claimed: number;
  recorded: number;
  held: number;
  applied: number;
  externalEffects: false;
};

const UUID = /^[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}$/i;
const MAX_BYTES = 4_096;

const deny = () => new Error("product_inbox_scope_denied");

export function resolveProductInboxScope(
  rawAuthorization: string | undefined,
  resolveSingleProductionConnection: (
    empresaId: string,
  ) => { empresaId: string; accountRef: string } | null,
): ProductInboxScope | null {
  if (rawAuthorization === undefined || rawAuthorization === "") return null;
  if (new TextEncoder().encode(rawAuthorization).byteLength > MAX_BYTES) throw deny();
  let value: unknown;
  try {
    value = JSON.parse(rawAuthorization);
  } catch {
    throw deny();
  }
  if (!value || typeof value !== "object" || Array.isArray(value)) throw deny();
  const authorization = value as Record<string, unknown>;
  const keys = ["accountRef", "empresaId", "enabled", "productId"];
  if (
    Object.keys(authorization).length !== keys.length ||
    !keys.every((key) => Object.hasOwn(authorization, key)) ||
    authorization.enabled !== true ||
    typeof authorization.empresaId !== "string" ||
    !UUID.test(authorization.empresaId) ||
    typeof authorization.productId !== "string" ||
    !UUID.test(authorization.productId) ||
    typeof authorization.accountRef !== "string"
  )
    throw deny();
  let connection: { empresaId: string; accountRef: string } | null;
  try {
    connection = resolveSingleProductionConnection(authorization.empresaId);
  } catch {
    throw deny();
  }
  if (
    !connection ||
    connection.empresaId !== authorization.empresaId ||
    connection.accountRef !== authorization.accountRef
  )
    throw deny();
  return {
    empresaId: authorization.empresaId,
    productId: authorization.productId,
    accountRef: connection.accountRef,
  };
}

const count = (value: unknown): value is number =>
  typeof value === "number" && Number.isSafeInteger(value) && value >= 0;

export async function processProductSubscriptionInbox(
  service: AsaasInboxWorkerService,
  scope: ProductInboxScope,
  limit = 25,
): Promise<ProductInboxReceipt> {
  if (!Number.isInteger(limit) || limit < 1 || limit > 100)
    throw new TypeError("invalid_product_inbox_worker_limit");
  const { data, error } = await service.rpc("eva_product_subscription_inbox_process", {
    p_empresa_id: scope.empresaId,
    p_product_id: scope.productId,
    p_account_ref: scope.accountRef,
    p_limit: limit,
  });
  if (error || !data || typeof data !== "object" || Array.isArray(data))
    throw new Error("product_inbox_worker_unavailable");
  const receipt = data as Record<string, unknown>;
  if (
    !count(receipt.claimed) ||
    !count(receipt.recorded) ||
    !count(receipt.held) ||
    !count(receipt.applied) ||
    receipt.externalEffects !== false
  )
    throw new Error("product_inbox_worker_unavailable");
  return {
    claimed: receipt.claimed,
    recorded: receipt.recorded,
    held: receipt.held,
    applied: receipt.applied,
    externalEffects: false,
  };
}

/** Off (null) unless EVA_MOBIPEDIDOS_ASAAS_INBOX_AUTHORIZATION names the scope. */
export async function processProductSubscriptionInboxFromEnvironment(
  service: AsaasInboxWorkerService,
  rawAuthorization: string | undefined,
  resolveSingleProductionConnection: (
    empresaId: string,
  ) => { empresaId: string; accountRef: string } | null,
): Promise<ProductInboxReceipt | null> {
  const scope = resolveProductInboxScope(rawAuthorization, resolveSingleProductionConnection);
  return scope ? await processProductSubscriptionInbox(service, scope) : null;
}

export type ProductCancelRetryReceipt = {
  attempted: number;
  cancelled: number;
  pending: number;
  skipped: number;
  failed: number;
  externalEffects: boolean;
};

export type ProductCancelRetryDependencies = {
  service: AsaasInboxWorkerService;
  /** The same checkout permit of the Edge; off means no RPC and no provider call. */
  effectsEnabled(empresaId: string): boolean;
  openProvider(
    route: ChargeRoute,
    subscriptionKey: string,
  ): Promise<SubscriptionChargeProvider | null>;
};

/**
 * Closes the cancellations the Edge left unconfirmed. Until then the store
 * cannot subscribe again and Asaas may keep charging, so this is what ends the
 * wait when nobody repeats the request. One item failing never stops the rest.
 */
export async function retryProductSubscriptionCancels(
  io: ProductCancelRetryDependencies,
  scope: ProductInboxScope,
  limit = 10,
): Promise<ProductCancelRetryReceipt | null> {
  if (!io.effectsEnabled(scope.empresaId)) return null;
  const { data, error } = await io.service.rpc("eva_product_subscription_cancel_due", {
    p_empresa_id: scope.empresaId,
    p_product_id: scope.productId,
    p_account_ref: scope.accountRef,
    p_limit: limit,
  });
  const items = (data as { items?: unknown } | null)?.items;
  if (error || !Array.isArray(items)) throw new Error("product_cancel_retry_unavailable");
  const receipt: ProductCancelRetryReceipt = {
    attempted: 0,
    cancelled: 0,
    pending: 0,
    skipped: 0,
    failed: 0,
    externalEffects: false,
  };
  for (const item of items as Record<string, unknown>[]) {
    try {
      const route = parseRecordedChargeRoute(item)?.route ?? null;
      const key = item.subscriptionKey;
      const provider =
        route &&
        typeof key === "string" &&
        typeof item.empresaId === "string" &&
        io.effectsEnabled(item.empresaId) &&
        (item.accountRef == null || item.accountRef === route.accountRef)
          ? await io.openProvider(route, key)
          : null;
      if (!route || !provider || typeof key !== "string") {
        receipt.skipped += 1;
        continue;
      }
      receipt.attempted += 1;
      receipt.externalEffects = true;
      const { outcome } = await settleProductCancellation(
        provider,
        item,
        route.accountRef,
        async (result, binding) => {
          const saved = await io.service.rpc("eva_product_subscription_cancel_record", {
            p_subscription_id: key,
            p_input: { outcome: result, ...binding },
          });
          if (saved.error) throw new Error("product_cancel_retry_unavailable");
          return saved.data as Record<string, unknown>;
        },
      );
      receipt[outcome === "UNKNOWN" ? "pending" : "cancelled"] += 1;
    } catch {
      receipt.failed += 1;
    }
  }
  return receipt;
}

/** Off (null) unless the scope and the checkout permit both allow it; never fails the inbox step. */
export async function retryProductSubscriptionCancelsFromEnvironment(
  io: ProductCancelRetryDependencies,
  rawAuthorization: string | undefined,
  resolveSingleProductionConnection: (
    empresaId: string,
  ) => { empresaId: string; accountRef: string } | null,
): Promise<ProductCancelRetryReceipt | { error: string; externalEffects: false } | null> {
  try {
    const scope = resolveProductInboxScope(rawAuthorization, resolveSingleProductionConnection);
    return scope ? await retryProductSubscriptionCancels(io, scope) : null;
  } catch {
    return { error: "product_cancel_retry_unavailable", externalEffects: false };
  }
}
