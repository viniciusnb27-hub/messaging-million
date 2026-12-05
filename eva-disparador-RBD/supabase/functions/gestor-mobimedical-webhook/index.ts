import { gestorServe } from "../_shared/gestor/serve.ts";
import {
  createProviderWebhookHandler,
  MOBIMEDICAL_WEBHOOK,
} from "../_shared/gestor/provider-webhook.ts";
import { supabaseProviderWebhookDependencies } from "../_shared/gestor/provider-webhook-supabase.ts";

// Autenticação em _shared/provider-webhook.ts (frente L8): sem GESTOR_MOBIMEDICAL_MODE o
// webhook recusa; "fake" só fora de produção; modo real exige HMAC com o
// segredo da empresa (quando houver) ou GESTOR_MOBIMEDICAL_WEBHOOK_SECRET.
gestorServe(
  createProviderWebhookHandler(MOBIMEDICAL_WEBHOOK, supabaseProviderWebhookDependencies(Deno.env)),
);
