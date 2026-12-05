import { createProviderWebhookHandler, MOBIMEDICAL_WEBHOOK } from "../_shared/provider-webhook.ts";
import { supabaseProviderWebhookDependencies } from "../_shared/provider-webhook-supabase.ts";

// Autenticação em _shared/provider-webhook.ts (frente L8): sem MOBIMEDICAL_MODE o
// webhook recusa; "fake" só fora de produção; modo real exige HMAC com o
// segredo da empresa (quando houver) ou MOBIMEDICAL_WEBHOOK_SECRET.
Deno.serve(
  createProviderWebhookHandler(MOBIMEDICAL_WEBHOOK, supabaseProviderWebhookDependencies(Deno.env)),
);
