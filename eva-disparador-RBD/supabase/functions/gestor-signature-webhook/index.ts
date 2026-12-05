import { gestorServe } from "../_shared/gestor/serve.ts";
import {
  createProviderWebhookHandler,
  SIGNATURE_WEBHOOK,
} from "../_shared/gestor/provider-webhook.ts";
import { supabaseProviderWebhookDependencies } from "../_shared/gestor/provider-webhook-supabase.ts";

// Autenticação em _shared/provider-webhook.ts (frente L8): sem GESTOR_SIGNATURE_MODE o
// webhook recusa; "fake" só fora de produção; modo real exige HMAC com o
// segredo da empresa (quando houver) ou GESTOR_SIGNATURE_WEBHOOK_SECRET.
gestorServe(
  createProviderWebhookHandler(SIGNATURE_WEBHOOK, supabaseProviderWebhookDependencies(Deno.env)),
);
