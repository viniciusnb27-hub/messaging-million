import { createClient } from "https://esm.sh/@supabase/supabase-js@2.49.4";
import { createLeadIntakeHandler, type RpcClient } from "../_shared/lead-intake.ts";

// Entrada pública de leads do site/landing page e link de WhatsApp com origem
// (verify_jwt = false). Desligada até a flag eva.lead_capture_ads da empresa da fonte.
// CORS só para os domínios cadastrados na fonte; honeypot e rate limit por IP e telefone.
let cached: RpcClient | null = null;

function serviceClient(): RpcClient | null {
  if (cached) return cached;
  const url = Deno.env.get("SUPABASE_URL");
  const key = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
  if (!url || !key) return null;
  cached = createClient(url, key, {
    auth: { persistSession: false, autoRefreshToken: false },
  }) as unknown as RpcClient;
  return cached;
}

Deno.serve(
  createLeadIntakeHandler({
    client: serviceClient,
    log: (event) => console.log(JSON.stringify(event)),
  }),
);
