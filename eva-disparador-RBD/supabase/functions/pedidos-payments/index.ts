import { createClient } from "https://esm.sh/@supabase/supabase-js@2.49.4";
import { openPixProvider } from "../_shared/pedidos-pix/provider.ts";
import { createPaymentsHandler, type PaymentsRpc } from "./core.ts";

// Webhook e worker do Pix do consumidor. Sempre ativos: sem conta cadastrada o webhook responde 404 e
// sem segredo o worker também. EVA_MOBIPEDIDOS_PIX_ENABLED só bloqueia a criação, no Order Core.
let cached: PaymentsRpc | null = null;

function serviceClient(): PaymentsRpc | null {
  if (cached) return cached;
  const url = Deno.env.get("SUPABASE_URL");
  const key = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
  if (!url || !key) return null;
  cached = createClient(url, key, {
    auth: { persistSession: false, autoRefreshToken: false },
    db: { schema: "pedidos" },
  }) as unknown as PaymentsRpc;
  return cached;
}

Deno.serve(
  createPaymentsHandler({
    client: serviceClient,
    providers: openPixProvider,
    workerSecret: Deno.env.get("EVA_MOBIPEDIDOS_PIX_WORKER_SECRET"),
    log: (event) => console.error(JSON.stringify(event)),
  }),
);
