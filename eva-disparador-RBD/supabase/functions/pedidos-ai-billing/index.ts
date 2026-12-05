// MobiPedidos: cobrança dos módulos de IA (MOBIPEDIDOS_IA e MOBIPEDIDOS_AUDIO).
// GET /status?restaurant_id=..., POST /trial, POST /subscribe, POST /cancel.
// Desligada por EVA_PEDIDOS_AI_BILLING_ENABLED (503) e, no banco, por 'eva_mobipedidos_ai_billing'.
// A assinatura usa o mesmo checkout do plano (runner de _shared/product-subscription-checkout.ts):
// mesma rota de cobrança, mesmo lease, mesmo Asaas e a mesma permissão de efeitos do MOBIPEDIDOS.
import { asaasEnvironment } from "../_shared/asaas-environment.ts";
import { resolveSingleProductionAsaasConnection } from "../_shared/asaas-webhook-auth.ts";
import { isCheckoutEffectsEnabled } from "../_shared/finance-sale-checkout-command.ts";
import {
  type ChargeRoute,
  parseChargeRouteSnapshot,
  parseRecordedChargeRoute,
  resolveChargeRoute,
} from "../_shared/payments/charge-routing.ts";
import { openSubscriptionChargeProvider } from "../_shared/payments/subscription-charge-provider.ts";
import {
  type ProductCheckoutDependencies,
  ProductCheckoutError,
  runProductCheckout,
  runProductCheckoutCancel,
} from "../_shared/product-subscription-checkout.ts";
import { resolveProductInboxScope } from "../_shared/product-subscription-inbox-worker.ts";
import {
  createServiceClient,
  createUserClient,
  errorResponse,
  handlePreflight,
  HttpError,
  jsonResponse,
  logEvent,
  readValidatedJson,
  requireUser,
  z,
} from "../_shared/request-security.ts";
import { BillingError, databaseError, handleBilling, routeOf } from "./core.ts";

// The connection the inbox worker reads: a route to any other account would never apply the module.
function servedConnection(): { empresaId: string; accountRef: string } | null {
  try {
    return resolveProductInboxScope(
      Deno.env.get("EVA_MOBIPEDIDOS_ASAAS_INBOX_AUTHORIZATION"),
      resolveSingleProductionAsaasConnection,
    );
  } catch {
    return null;
  }
}

const MESSAGE = "Não foi possível concluir agora. Tente novamente.";

Deno.serve(async (request) => {
  const preflight = handlePreflight(request);
  if (preflight) return preflight;
  try {
    const enabled = Deno.env.get("EVA_PEDIDOS_AI_BILLING_ENABLED") === "true";
    // Com a flag desligada só trial e subscribe respondem 503 (no handleBilling).
    const actor = await requireUser(request);
    const url = new URL(request.url);
    const body = request.method === "POST" ? await readValidatedJson(request, z.unknown()) : null;
    const userClient = createUserClient(request);
    const service = createServiceClient();

    const userRpc = async (name: string, parameters: Record<string, unknown>) => {
      const { data, error } = await userClient.rpc(name, parameters);
      if (error || !data || typeof data !== "object" || Array.isArray(data))
        throw databaseError(error);
      return data as Record<string, unknown>;
    };
    const checkoutRpc = async (name: string, parameters: Record<string, unknown>) => {
      const { data, error } = await userClient.rpc(name, parameters);
      if (error || !data || typeof data !== "object" || Array.isArray(data)) {
        const refused = databaseError(error);
        throw new ProductCheckoutError(refused.httpStatus, refused.code);
      }
      return data as Record<string, unknown>;
    };

    // Same wiring as eva-product-checkout: only prepare differs (module RPC instead of plan RPC).
    const checkoutDeps = (
      prepareModule: ProductCheckoutDependencies["prepare"],
    ): ProductCheckoutDependencies => ({
      prepare: prepareModule,
      requestCancel: async (subscriptionKey: string) =>
        await checkoutRpc("eva_product_checkout_cancel", { p_subscription_id: subscriptionKey }),
      command: async (action: string, payload: Record<string, unknown>) => {
        const { data, error } = await service.rpc("eva_product_subscription_command", {
          p_actor_user_id: actor.id,
          p_action: action,
          p_input: payload,
        });
        if (error || !data || typeof data !== "object")
          throw new ProductCheckoutError(503, "product_checkout_state_unavailable");
        return data as Record<string, unknown>;
      },
      effectsEnabled: (empresaId: string) =>
        isCheckoutEffectsEnabled(Deno.env.toObject(), empresaId, "MOBIPEDIDOS"),
      resolveRoute: async (empresaId: string) => {
        const environment = asaasEnvironment();
        const { data, error } = await service.rpc("eva_payment_route_inputs", {
          p_product_code: "MOBIPEDIDOS",
          p_charge_kind: "SUBSCRIPTION",
          p_seller_empresa_id: empresaId,
          p_environment: environment,
        });
        const snapshot = error ? null : parseChargeRouteSnapshot(data);
        if (!snapshot) throw new ProductCheckoutError(503, "product_checkout_route_unavailable");
        return resolveChargeRoute({
          ...snapshot,
          sellerEmpresaId: empresaId,
          environment,
          defaultAccountRef: (receiver) =>
            resolveSingleProductionAsaasConnection(receiver)?.accountRef ?? null,
          servedConnection: servedConnection(),
        });
      },
      route: async (subscriptionKey: string, route: ChargeRoute | null) => {
        const { data, error } = await service.rpc("eva_product_subscription_route", {
          p_actor_user_id: actor.id,
          p_subscription_id: subscriptionKey,
          p_route: route,
        });
        const recorded = error ? null : parseRecordedChargeRoute(data);
        if (!recorded) throw new ProductCheckoutError(503, "product_checkout_route_unavailable");
        return recorded;
      },
      openProvider: (route: ChargeRoute, frozenSubscriptionKey?: string) =>
        openSubscriptionChargeProvider(service, route, asaasEnvironment(), frozenSubscriptionKey),
      log: logEvent,
    });

    const result = await handleBilling(
      {
        enabled,
        status: async (restaurantId) =>
          await userRpc("eva_mobipedidos_ai_modules_status", { p_restaurant_id: restaurantId }),
        trial: async (restaurantId, moduleCode) =>
          await userRpc("eva_mobipedidos_ai_module_trial_start", {
            p_restaurant_id: restaurantId,
            p_module_code: moduleCode,
          }),
        subscribe: async (input) => {
          const deps = checkoutDeps(
            async () => await checkoutRpc("eva_mobipedidos_ai_module_prepare", { p_input: input }),
          );
          return await runProductCheckout(deps, {
            product_code: "MOBIPEDIDOS",
            restaurant_id: input.restaurant_id,
            plan_code: input.module_code,
            idempotency_key: input.idempotency_key,
            customer: input.customer,
          });
        },
        cancelModule: async (restaurantId, moduleCode) =>
          await userRpc("eva_mobipedidos_ai_module_cancel", {
            p_restaurant_id: restaurantId,
            p_module_code: moduleCode,
          }),
        cancelSubscription: async (subscriptionKey) =>
          await runProductCheckoutCancel(
            checkoutDeps(async () => {
              throw new ProductCheckoutError(409, "product_checkout_not_available");
            }),
            subscriptionKey,
          ),
        newIdempotencyKey: () => crypto.randomUUID(),
      },
      {
        method: request.method,
        route: routeOf(url.pathname),
        queryRestaurantId: url.searchParams.get("restaurant_id"),
        body,
      },
    );
    return jsonResponse(request, result.httpStatus, result.body);
  } catch (error) {
    if (error instanceof BillingError || error instanceof ProductCheckoutError)
      return errorResponse(request, new HttpError(error.httpStatus, error.code, MESSAGE));
    return errorResponse(request, error);
  }
});
