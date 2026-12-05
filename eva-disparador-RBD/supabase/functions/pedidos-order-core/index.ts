import { createClient } from "https://esm.sh/@supabase/supabase-js@2.49.4";
import { openPixProvider } from "../_shared/pedidos-pix/provider.ts";
import {
  createMemoryRateLimiter,
  createOrderCoreHandler,
  createSharedRateLimiter,
  parseOrigins,
  positiveInt,
  type RpcClient,
} from "./core.ts";

// Public MobiPedidos checkout, storefront and tracking (verify_jwt = false).
// Off until EVA_PEDIDOS_ORDER_CORE_ENABLED=true. The service role only calls
// the pedidos RPCs granted to it; no Access-Control-Allow-Origin wildcard.
let cached: RpcClient | null = null;

function serviceClient(): RpcClient | null {
  if (cached) return cached;
  const url = Deno.env.get("SUPABASE_URL");
  const key = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
  if (!url || !key) return null;
  cached = createClient(url, key, {
    auth: { persistSession: false, autoRefreshToken: false },
    db: { schema: "pedidos" },
  }) as unknown as RpcClient;
  return cached;
}

const rateWindowMs = positiveInt(Deno.env.get("PEDIDOS_RATE_WINDOW_MS"), 60_000);
const checkoutRateLimit = positiveInt(Deno.env.get("PEDIDOS_CHECKOUT_RATE_LIMIT"), 20);
const readRateLimit = positiveInt(Deno.env.get("PEDIDOS_READ_RATE_LIMIT"), 120);
const checkoutSlugRateLimit = positiveInt(Deno.env.get("PEDIDOS_CHECKOUT_SLUG_RATE_LIMIT"), 300);
const log = (event: Record<string, unknown>) => console.error(JSON.stringify(event));
// Desligado por padrão: com PEDIDOS_RATE_LIMIT_SHARED=true o limite vale entre instâncias (banco),
// com o limitador em memória como reserva se a RPC falhar.
const shared = Deno.env.get("PEDIDOS_RATE_LIMIT_SHARED") === "true";
const checkoutMemory = createMemoryRateLimiter(checkoutRateLimit, rateWindowMs);
const readMemory = createMemoryRateLimiter(readRateLimit, rateWindowMs);
const checkoutSlugMemory = createMemoryRateLimiter(checkoutSlugRateLimit, rateWindowMs);

Deno.serve(
  createOrderCoreHandler({
    enabled: Deno.env.get("EVA_PEDIDOS_ORDER_CORE_ENABLED") === "true",
    client: serviceClient,
    allowedOrigins: parseOrigins(Deno.env.get("PEDIDOS_APP_ORIGINS")),
    checkoutLimiter: shared
      ? createSharedRateLimiter(serviceClient, checkoutRateLimit, rateWindowMs, checkoutMemory, log)
      : checkoutMemory,
    checkoutSlugLimiter: shared
      ? createSharedRateLimiter(
          serviceClient,
          checkoutSlugRateLimit,
          rateWindowMs,
          checkoutSlugMemory,
          log,
        )
      : checkoutSlugMemory,
    readLimiter: shared
      ? createSharedRateLimiter(serviceClient, readRateLimit, rateWindowMs, readMemory, log)
      : readMemory,
    pixEnabled: Deno.env.get("EVA_MOBIPEDIDOS_PIX_ENABLED") === "true",
    pixProviders: openPixProvider,
    log,
  }),
);
