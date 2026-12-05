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
  ProductCheckoutError,
  runProductCheckout,
  runProductCheckoutCancel,
  runProductPlanChange,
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
  requirePost,
  requireUser,
  z,
} from "../_shared/request-security.ts";

const uuid = z.string().uuid();
const checkoutSchema = z
  .object({
    product_code: z.literal("MOBIPEDIDOS"),
    restaurant_id: uuid,
    plan_code: z.enum(["COMPLETO", "IA"]),
    idempotency_key: uuid,
    customer: z
      .object({
        legal_name: z.string().trim().min(3).max(180),
        // CPF for people; CNPJ for companies. The database rechecks both.
        document: z.string().regex(/^(?:\d{11}|\d{14})$/),
        phone: z.string().regex(/^\d{10,13}$/),
      })
      .strict(),
  })
  .strict();
const changePlanSchema = z
  .object({
    change_plan: z
      .object({ subscription_key: uuid, plan_code: z.enum(["COMPLETO", "IA"]) })
      .strict(),
  })
  .strict();
const schema = z.union([
  checkoutSchema,
  changePlanSchema,
  z.object({ cancel_subscription_key: uuid }).strict(),
]);

// Stable database refusals the store screen can explain; anything else is generic.
const DATABASE_CODE =
  /^(?:product_checkout_[a-z_]{3,60}|product_subscription_[a-z_]{3,60}|MP-[A-Z]{2,20}-\d{3}-[A-Z_]{2,40})$/;

// The connection the inbox worker reads: a route to any other account would never apply the plan.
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

function databaseError(error: unknown): HttpError {
  const message = (error as { message?: unknown } | null)?.message;
  return new HttpError(
    409,
    typeof message === "string" && DATABASE_CODE.test(message)
      ? message
      : "product_checkout_not_available",
    "Não foi possível preparar a assinatura. Confira os dados e tente novamente.",
  );
}

Deno.serve(async (request) => {
  const preflight = handlePreflight(request);
  if (preflight) return preflight;
  try {
    requirePost(request);
    const actor = await requireUser(request);
    const input = await readValidatedJson(request, schema);
    const userClient = createUserClient(request);
    const service = createServiceClient();
    const rpc = async (
      client: typeof service,
      name: string,
      parameters: Record<string, unknown>,
    ) => {
      const { data, error } = await client.rpc(name, parameters);
      if (error || !data || typeof data !== "object" || Array.isArray(data))
        throw databaseError(error);
      return data as Record<string, unknown>;
    };
    const deps = {
      prepare: async (value: Record<string, unknown>) =>
        await rpc(userClient, "eva_product_checkout_prepare", { p_input: value }),
      requestCancel: async (subscriptionKey: string) =>
        await rpc(userClient, "eva_product_checkout_cancel", {
          p_subscription_id: subscriptionKey,
        }),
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
    };
    const serviceRow = async (name: string, parameters: Record<string, unknown>) => {
      const { data, error } = await service.rpc(name, parameters);
      if (error || !data || typeof data !== "object" || Array.isArray(data))
        throw new ProductCheckoutError(503, "product_checkout_state_unavailable");
      return data as Record<string, unknown>;
    };
    const result =
      "change_plan" in input
        ? await runProductPlanChange(
            {
              effectsEnabled: deps.effectsEnabled,
              route: deps.route,
              openProvider: deps.openProvider,
              requestChange: async (subscriptionKey, planCode) =>
                await rpc(userClient, "eva_product_checkout_change_plan", {
                  p_input: { subscription_key: subscriptionKey, plan_code: planCode },
                }),
              target: async (subscriptionKey) =>
                await serviceRow("eva_product_subscription_plan_change_target", {
                  p_actor_user_id: actor.id,
                  p_subscription_id: subscriptionKey,
                }),
              settle: async (subscriptionKey, outcome) =>
                await serviceRow("eva_product_subscription_plan_change_settle", {
                  p_actor_user_id: actor.id,
                  p_subscription_id: subscriptionKey,
                  p_outcome: outcome,
                }),
            },
            input.change_plan.subscription_key,
            input.change_plan.plan_code,
          )
        : "cancel_subscription_key" in input
          ? await runProductCheckoutCancel(deps, input.cancel_subscription_key)
          : await runProductCheckout(deps, input);
    return jsonResponse(request, result.httpStatus, result.body);
  } catch (error) {
    if (error instanceof ProductCheckoutError)
      return errorResponse(
        request,
        new HttpError(error.httpStatus, error.code, "Pagamento indisponível no momento."),
      );
    return errorResponse(request, error);
  }
});
