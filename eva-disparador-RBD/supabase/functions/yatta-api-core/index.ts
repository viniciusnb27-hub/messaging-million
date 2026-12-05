import { createClient } from "https://esm.sh/@supabase/supabase-js@2.49.4";
import { createMemoryRateLimiter } from "../pedidos-order-core/core.ts";
import { createCoreHandler, type CoreStore, type IntrospectResult } from "./core.ts";
import { type ClaimedDelivery, createWebhookDispatcher } from "./delivery.ts";

// verify_jwt = false: quem chama é o parceiro, com o token de yatta-api-token.
// Desligada até EVA_API_CORE_ENABLED=true. A entrega de webhook tem flag própria
// (EVA_API_WEBHOOK_DELIVERY_ENABLED) e segredo próprio (EVA_API_WEBHOOK_DISPATCH_SECRET), e não
// há agendamento: ninguém chama o despacho sozinho.
const limiter = createMemoryRateLimiter(120, 60_000);

const service = createClient(
  Deno.env.get("SUPABASE_URL") ?? "",
  Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") ?? "",
  { auth: { persistSession: false, autoRefreshToken: false } },
);

async function call<T>(name: string, args: Record<string, unknown>): Promise<T> {
  const { data, error } = await service.rpc(name, args);
  if (error) throw error;
  return data as T;
}

const client = (scope: { apiClientId: string; empresaId: string }) => ({
  p_api_client_id: scope.apiClientId,
  p_empresa_id: scope.empresaId,
});

async function resolveHost(hostname: string): Promise<string[]> {
  const settled = await Promise.allSettled([
    Deno.resolveDns(hostname, "A"),
    Deno.resolveDns(hostname, "AAAA"),
  ]);
  return settled.flatMap((item) => (item.status === "fulfilled" ? item.value : []));
}

const store: CoreStore = {
  me: (scope) => call("eva_api_core_me", client(scope)),
  listEndpoints: (scope, input) =>
    call("eva_api_webhook_endpoint_list", {
      ...client(scope),
      p_limit: input.limit,
      p_cursor: input.cursor,
    }),
  getEndpoint: (scope, endpointId) =>
    call("eva_api_webhook_endpoint_get", { ...client(scope), p_endpoint_id: endpointId }),
  createEndpoint: (scope, input) =>
    call("eva_api_webhook_endpoint_create", {
      ...client(scope),
      p_idempotency_key: input.idempotencyKey,
      p_request_hash: input.requestHash,
      p_url: input.url,
      p_events: input.events,
    }),
  updateEndpoint: (scope, input) =>
    call("eva_api_webhook_endpoint_update", {
      ...client(scope),
      p_endpoint_id: input.endpointId,
      p_idempotency_key: input.idempotencyKey,
      p_request_hash: input.requestHash,
      p_url: input.url,
      p_events: input.events,
      p_enabled: input.enabled,
    }),
  deleteEndpoint: (scope, endpointId) =>
    call("eva_api_webhook_endpoint_delete", { ...client(scope), p_endpoint_id: endpointId }),
  rotateSecret: (scope, input) =>
    call("eva_api_webhook_endpoint_rotate_secret", {
      ...client(scope),
      p_endpoint_id: input.endpointId,
      p_idempotency_key: input.idempotencyKey,
      p_request_hash: input.requestHash,
    }),
  testEndpoint: (scope, input) =>
    call("eva_api_webhook_endpoint_test", {
      ...client(scope),
      p_endpoint_id: input.endpointId,
      p_idempotency_key: input.idempotencyKey,
      p_request_hash: input.requestHash,
    }),
  listEvents: (scope, input) =>
    call("eva_api_event_list", {
      ...client(scope),
      p_limit: input.limit,
      p_cursor: input.cursor,
      p_type: input.type,
    }),
  redeliverEvent: (scope, input) =>
    call("eva_api_event_redeliver", {
      ...client(scope),
      p_event_id: input.eventId,
      p_idempotency_key: input.idempotencyKey,
      p_request_hash: input.requestHash,
    }),
  usage: (scope, period) => call("eva_api_usage_get", { ...client(scope), p_period: period }),
};

const log = (event: Record<string, unknown>) => console.error(JSON.stringify(event));

Deno.serve(
  createCoreHandler({
    enabled: Deno.env.get("EVA_API_CORE_ENABLED") === "true",
    environment: Deno.env.get("EVA_API_CORE_ENVIRONMENT") === "sandbox" ? "sandbox" : "production",
    allow: (key) => limiter(key, Date.now()).allowed,
    log,
    introspect: (tokenHash) =>
      call<IntrospectResult>("eva_api_token_introspect", { p_token_hash: tokenHash }),
    store,
    delivery: {
      enabled: Deno.env.get("EVA_API_WEBHOOK_DELIVERY_ENABLED") === "true",
      secret: Deno.env.get("EVA_API_WEBHOOK_DISPATCH_SECRET") ?? null,
      dispatch: createWebhookDispatcher({
        claim: (limit) =>
          call<ClaimedDelivery[]>("eva_api_webhook_deliveries_claim", { p_limit: limit }),
        finish: (input) =>
          call("eva_api_webhook_delivery_finish", {
            p_delivery_id: input.deliveryId,
            p_ok: input.ok,
            p_status_code: input.statusCode,
            p_error: input.error,
          }),
        resolve: resolveHost,
        fetch,
        now: Date.now,
        log,
      }),
    },
  }),
);
