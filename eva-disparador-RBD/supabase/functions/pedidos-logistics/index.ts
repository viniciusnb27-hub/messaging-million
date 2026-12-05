import { createClient } from "https://esm.sh/@supabase/supabase-js@2.49.4";
import { OD_PARTNERS } from "./providers.ts";
import { createLogisticsHandler, createMemoryLimiter, type RpcClient } from "./core.ts";

// MobiPedidos x Freemobi e Foody (Open Delivery Logistics). verify_jwt = false: webhooks usam HMAC,
// rotas de usuário validam o JWT dentro do banco (papéis de despacho). Off até
// EVA_PEDIDOS_LOGISTICS_ENABLED=true. As URLs dos provedores vêm do ambiente, nunca da loja.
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

function userClient(authorization: string): RpcClient | null {
  const url = Deno.env.get("SUPABASE_URL");
  const key = Deno.env.get("SUPABASE_ANON_KEY");
  if (!url || !key) return null;
  return createClient(url, key, {
    auth: { persistSession: false, autoRefreshToken: false },
    global: { headers: { Authorization: authorization } },
    db: { schema: "pedidos" },
  }) as unknown as RpcClient;
}

const origins = (Deno.env.get("PEDIDOS_APP_ORIGINS") ?? "")
  .split(",")
  .map((o) => o.trim())
  .filter(Boolean);

Deno.serve(
  createLogisticsHandler({
    enabled: Deno.env.get("EVA_PEDIDOS_LOGISTICS_ENABLED") === "true",
    service: serviceClient,
    user: userClient,
    fetchFn: fetch,
    baseUrl: Deno.env.get("FREEMOBI_OD_BASE_URL") ?? null,
    tokenUrl: Deno.env.get("FREEMOBI_OD_TOKEN_URL") ?? null,
    foody: {
      baseUrl: Deno.env.get("FOODY_OD_BASE_URL") ?? null,
      tokenUrl: Deno.env.get("FOODY_OD_TOKEN_URL") ?? null,
    },
    endpoints: Object.fromEntries(
      OD_PARTNERS.map((c) => [
        c.id,
        {
          baseUrl: Deno.env.get(c.baseUrlEnv) ?? null,
          tokenUrl: Deno.env.get(c.tokenUrlEnv) ?? null,
        },
      ]),
    ),
    allowedOrigins: origins,
    sweepSecret: Deno.env.get("PEDIDOS_LOGISTICS_SWEEP_SECRET") ?? null,
    quoteLimiter: createMemoryLimiter(30, 60_000),
    quoteSlugLimiter: createMemoryLimiter(300, 60_000),
    log: (event) => console.error(JSON.stringify(event)),
  }),
);
