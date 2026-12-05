import { createClient } from "https://esm.sh/@supabase/supabase-js@2.49.4";
import { createMemoryRateLimiter } from "../pedidos-order-core/core.ts";
import {
  createLogisticsHandler,
  createMemoryLimiter,
  type RpcClient,
} from "../pedidos-logistics/core.ts";
import {
  createCardapioHandler,
  type CredentialScope,
  type IntrospectResult,
  type LogisticsCall,
} from "./core.ts";

// verify_jwt = false: quem chama é o parceiro, com o token de yatta-api-token (ou o operador
// logístico, com assinatura HMAC). Desligada até EVA_API_CARDAPIO_ENABLED=true. A logística
// reaproveita o handler de pedidos-logistics em processo e continua atrás de
// EVA_PEDIDOS_LOGISTICS_ENABLED e do flag od_logistics_enabled: nada sai para a Freemobi sem eles.
const limiter = createMemoryRateLimiter(120, 60_000);
const webhookLimiter = createMemoryRateLimiter(600, 60_000);
const quoteSlugLimiter = createMemoryLimiter(300, 60_000);
// O teto por credencial já vale antes; o teto por IP de pedidos-logistics não se aplica aqui.
const noIpLimit = { check: () => ({ allowed: true, retryAfterSeconds: 0 }) };

const url = Deno.env.get("SUPABASE_URL") ?? "";
const key = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") ?? "";
const options = { auth: { persistSession: false, autoRefreshToken: false } };
const service = createClient(url, key, options);
const pedidos = createClient(url, key, { ...options, db: { schema: "pedidos" } });

async function call<T>(name: string, args: Record<string, unknown>): Promise<T> {
  const { data, error } = await service.rpc(name, args);
  if (error) throw error;
  return data as T;
}

// Troca a autorização por usuário (auth.uid) do pedidos-logistics pelo recorte parceiro -> loja.
// As respostas têm o mesmo formato, então o handler original faz todo o resto.
function partnerClient(scope: CredentialScope): RpcClient {
  const base = { p_api_client_id: scope.apiClientId, p_empresa_id: scope.empresaId };
  const map: Record<string, [string, (a: Record<string, unknown>) => Record<string, unknown>]> = {
    mobipedidos_od_authorize_credentials: [
      "eva_api_cd_logistics_authorize",
      (a) => ({ p_store_id: a.p_restaurant_id }),
    ],
    mobipedidos_od_request_dispatch: [
      "eva_api_cd_delivery_request",
      (a) => ({ p_order_id: a.p_order_id, p_idempotency_key: a.p_idempotency_key }),
    ],
    mobipedidos_od_request_cancel: [
      "eva_api_cd_delivery_cancel_request",
      (a) => ({ p_order_id: a.p_order_id, p_reason: a.p_reason }),
    ],
    mobipedidos_od_authorize_action: [
      "eva_api_cd_delivery_authorize",
      (a) => ({ p_order_id: a.p_order_id, p_action: a.p_action }),
    ],
  };
  return {
    rpc(fn, args) {
      const hit = map[fn];
      if (!hit)
        return Promise.resolve({ data: null, error: { message: "MP-DELIVERY-403-FORBIDDEN" } });
      return service.rpc(hit[0], { ...base, ...hit[1](args) }) as unknown as ReturnType<
        RpcClient["rpc"]
      >;
    },
  };
}

const origins: string[] = [];

function logistics(input: LogisticsCall): Promise<Response> {
  const handler = createLogisticsHandler({
    enabled: Deno.env.get("EVA_PEDIDOS_LOGISTICS_ENABLED") === "true",
    service: () => pedidos as unknown as RpcClient,
    user: () => (input.scope ? partnerClient(input.scope) : null),
    fetchFn: fetch,
    baseUrl: Deno.env.get("FREEMOBI_OD_BASE_URL") ?? null,
    tokenUrl: Deno.env.get("FREEMOBI_OD_TOKEN_URL") ?? null,
    allowedOrigins: origins,
    sweepSecret: null,
    quoteLimiter: noIpLimit,
    quoteSlugLimiter,
    log: (event) => console.error(JSON.stringify(event)),
  });
  return handler(
    new Request(`https://internal.invalid/pedidos-logistics${input.path}`, {
      method: input.method,
      headers: input.headers,
      body: input.method === "GET" ? undefined : input.body,
    }),
  );
}

Deno.serve(
  createCardapioHandler({
    enabled: Deno.env.get("EVA_API_CARDAPIO_ENABLED") === "true",
    environment:
      Deno.env.get("EVA_API_CARDAPIO_ENVIRONMENT") === "sandbox" ? "sandbox" : "production",
    allow: (id, bucket) =>
      (bucket === "webhook" ? webhookLimiter : limiter)(id, Date.now()).allowed,
    log: (event) => console.error(JSON.stringify(event)),
    introspect: (tokenHash) =>
      call<IntrospectResult>("eva_api_token_introspect", { p_token_hash: tokenHash }),
    rpc: (name, args) => call<unknown>(name, args),
    logistics,
  }),
);
