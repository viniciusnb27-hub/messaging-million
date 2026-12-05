import { createClient } from "https://esm.sh/@supabase/supabase-js@2.49.4";
import { createOrderingHandler, type RpcClient } from "./core.ts";
import { createMemoryRateLimiter } from "../pedidos-order-core/core.ts";

// Order API do Open Delivery para PDVs e integradores (verify_jwt = false: OAuth2 próprio).
// Desligada até EVA_PEDIDOS_OD_ORDERING_ENABLED=true. A service role só chama as RPCs
// mobipedidos_od_*, que resolvem a loja pelo token dentro do banco.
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

const tokenHit = createMemoryRateLimiter(30, 60_000, 10_000);

Deno.serve(
  createOrderingHandler({
    enabled: Deno.env.get("EVA_PEDIDOS_OD_ORDERING_ENABLED") === "true",
    service: serviceClient,
    fetchFn: fetch,
    sweepSecret: Deno.env.get("PEDIDOS_OD_ORDERING_SWEEP_SECRET") ?? null,
    publicBaseUrl: Deno.env.get("PEDIDOS_OD_ORDERING_PUBLIC_URL") ?? null,
    resolveHost: async (host) => {
      const [a, aaaa] = await Promise.all([
        Deno.resolveDns(host, "A").catch(() => [] as string[]),
        Deno.resolveDns(host, "AAAA").catch(() => [] as string[]),
      ]);
      return [...a, ...aaaa];
    },
    tokenLimiter: { check: (key) => tokenHit(key, Date.now()) },
    log: (event) => console.error(JSON.stringify(event)),
  }),
);
