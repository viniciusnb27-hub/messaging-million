import { createClient } from "https://esm.sh/@supabase/supabase-js@2.49.4";
import {
  createMemoryRateLimiter,
  createSharedRateLimiter,
  positiveInt,
  type RpcClient,
} from "../pedidos-order-core/core.ts";
import { createClientErrorHandler, parseOrigins } from "./core.ts";

// Erro do SPA do lojista (verify_jwt = false: o navegador usa a chave pública).
// Desligado até EVA_PEDIDOS_CLIENT_ERROR_ENABLED=true. Só service role grava, por RPC.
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

const windowMs = positiveInt(Deno.env.get("PEDIDOS_RATE_WINDOW_MS"), 60_000);
const limit = positiveInt(Deno.env.get("PEDIDOS_CLIENT_ERROR_RATE_LIMIT"), 10);
const log = (event: Record<string, unknown>) => console.error(JSON.stringify(event));
const memory = createMemoryRateLimiter(limit, windowMs);

Deno.serve(
  createClientErrorHandler({
    enabled: Deno.env.get("EVA_PEDIDOS_CLIENT_ERROR_ENABLED") === "true",
    client: serviceClient,
    allowedOrigins: parseOrigins(Deno.env.get("PEDIDOS_APP_ORIGINS")),
    limiter:
      Deno.env.get("PEDIDOS_RATE_LIMIT_SHARED") === "true"
        ? createSharedRateLimiter(serviceClient, limit, windowMs, memory, log)
        : memory,
    log,
  }),
);
