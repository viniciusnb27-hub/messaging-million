import { asaasEnvironment } from "../_shared/asaas-environment.ts";
import { resolveSingleProductionAsaasConnection } from "../_shared/asaas-webhook-auth.ts";
import { isCheckoutEffectsEnabled } from "../_shared/finance-sale-checkout-command.ts";
import { sha256Hex } from "../_shared/hash.ts";
import {
  parseChargeRouteSnapshot,
  parseRecordedChargeRoute,
  resolveChargeRoute,
  type ChargeRoute,
} from "../_shared/payments/charge-routing.ts";
import { openSubscriptionChargeProvider } from "../_shared/payments/subscription-charge-provider.ts";
import {
  PRODUCT_SALE_CODE,
  runProductSaleAccept,
  type ProductSaleDependencies,
} from "../_shared/product-sale.ts";
import { ProductCheckoutError } from "../_shared/product-subscription-checkout.ts";
import { resolveProductInboxScope } from "../_shared/product-subscription-inbox-worker.ts";
import {
  createServiceClient,
  errorResponse,
  handlePreflight,
  HttpError,
  jsonResponse,
  logEvent,
  readValidatedJson,
  requirePost,
  z,
} from "../_shared/request-security.ts";

// Página pública /contratar do MobiPedidos. Sem JWT: quem compra ainda não tem conta.
// Duas travas: EVA_MOBIPEDIDOS_SALE_ENABLED aqui e a flag eva_mobipedidos_commercial no banco.
// A cobrança ainda passa pela permissão de checkout de sempre. Preço nunca vem do navegador.

const uuid = z.string().uuid();
const token = z.string().regex(/^[0-9a-f]{48}$/);
const schema = z.discriminatedUnion("action", [
  z.object({ action: z.literal("offer"), token: token.optional() }).strict(),
  z
    .object({
      action: z.literal("accept"),
      token: token.optional(),
      plan_code: z.enum(["COMPLETO", "IA"]),
      idempotency_key: uuid,
      store_name: z.string().trim().min(2).max(120),
      accepted_terms_version: z.string().min(1).max(60),
      customer: z
        .object({
          legal_name: z.string().trim().min(3).max(180),
          document: z.string().regex(/^(?:\d{11}|\d{14})$/),
          phone: z.string().regex(/^\d{10,13}$/),
          email: z.string().trim().email().max(320),
        })
        .strict(),
    })
    .strict(),
  z
    .object({ action: z.literal("status"), status_token: z.string().regex(/^[0-9a-f]{64}$/) })
    .strict(),
]);

const LIMITS = { offer: [60, 60], accept: [5, 600], status: [60, 60] } as const;

function databaseError(error: unknown): HttpError {
  const message = (error as { message?: unknown } | null)?.message;
  const code =
    typeof message === "string" && PRODUCT_SALE_CODE.test(message)
      ? message
      : "product_sale_not_available";
  return new HttpError(409, code, "Não foi possível concluir. Confira os dados e tente de novo.");
}

function randomHex(bytes: number): string {
  const values = crypto.getRandomValues(new Uint8Array(bytes));
  return Array.from(values, (value) => value.toString(16).padStart(2, "0")).join("");
}

// A conexão que o worker do inbox lê: rota para outra conta nunca aplicaria o plano.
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

Deno.serve(async (request) => {
  const preflight = handlePreflight(request);
  if (preflight) return preflight;
  try {
    requirePost(request);
    if (Deno.env.get("EVA_MOBIPEDIDOS_SALE_ENABLED") !== "true")
      throw new HttpError(404, "product_sale_disabled", "Contratação online indisponível.");
    const input = await readValidatedJson(request, schema);
    const service = createServiceClient();
    // Só o cf-connecting-ip da borda: x-forwarded-for vem do cliente e furaria o limite.
    const ip = request.headers.get("cf-connecting-ip")?.trim() || "unknown";
    const ipHash = await sha256Hex(ip);
    const [limit, windowSeconds] = LIMITS[input.action];
    const { data: allowed, error: limitError } = await service.rpc(
      "consume_public_simulator_rate_limit",
      {
        p_rate_key: `product-sale:${input.action}:${ipHash}`,
        p_limit: limit,
        p_window_seconds: windowSeconds,
      },
    );
    if (limitError)
      throw new HttpError(500, "rate_limit_failed", "Falha ao proteger esta operação.");
    if (allowed !== true) throw new HttpError(429, "rate_limited", "Tente novamente em instantes.");

    const row = async (name: string, parameters: Record<string, unknown>) => {
      const { data, error } = await service.rpc(name, parameters);
      if (error || !data || typeof data !== "object" || Array.isArray(data))
        throw databaseError(error);
      return data as Record<string, unknown>;
    };

    if (input.action === "offer")
      return jsonResponse(
        request,
        200,
        await row("eva_product_sale_offer", {
          p_token_hash: input.token ? await sha256Hex(input.token) : null,
        }),
      );
    if (input.action === "status")
      return jsonResponse(
        request,
        200,
        await row("eva_product_sale_status", {
          p_status_token_hash: await sha256Hex(input.status_token),
        }),
      );

    const statusToken = randomHex(32);
    const deps: ProductSaleDependencies = {
      accept: async (value) => await row("eva_product_sale_accept", { p_input: value }),
      requestCancel: () => {
        throw new ProductCheckoutError(503, "product_checkout_unavailable");
      },
      command: async (actorKey, action, payload) => {
        const { data, error } = await service.rpc("eva_product_subscription_command", {
          p_actor_user_id: actorKey,
          p_action: action,
          p_input: payload,
        });
        if (error || !data || typeof data !== "object")
          throw new ProductCheckoutError(503, "product_checkout_state_unavailable");
        return data as Record<string, unknown>;
      },
      effectsEnabled: (empresaId) =>
        isCheckoutEffectsEnabled(Deno.env.toObject(), empresaId, "MOBIPEDIDOS"),
      resolveRoute: async (empresaId) => {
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
      route: async (actorKey, subscriptionKey, route) => {
        const { data, error } = await service.rpc("eva_product_subscription_route", {
          p_actor_user_id: actorKey,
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
    const result = await runProductSaleAccept(
      deps,
      {
        token_hash: input.token ? await sha256Hex(input.token) : null,
        status_token_hash: await sha256Hex(statusToken),
        plan_code: input.plan_code,
        idempotency_key: input.idempotency_key,
        store_name: input.store_name,
        accepted_terms_version: input.accepted_terms_version,
        ip_hash: ipHash,
        user_agent_hash: await sha256Hex(request.headers.get("user-agent") ?? ""),
        customer: input.customer,
      },
      statusToken,
    );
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
