import { createProviderWebhookHandler, PAGLOG_WEBHOOK } from "../_shared/provider-webhook.ts";
import { supabaseProviderWebhookDependencies } from "../_shared/provider-webhook-supabase.ts";

// Autenticação em _shared/provider-webhook.ts (frente L8): sem PAGLOG_MODE o
// webhook recusa; "fake" só fora de produção; modo real exige HMAC com o
// segredo da empresa (quando houver) ou PAGLOG_WEBHOOK_SECRET.
Deno.serve(
  createProviderWebhookHandler(PAGLOG_WEBHOOK, supabaseProviderWebhookDependencies(Deno.env)),
);
