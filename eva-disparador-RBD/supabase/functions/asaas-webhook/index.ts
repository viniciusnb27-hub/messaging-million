import { authenticateAsaasWebhook } from "../_shared/asaas-webhook-auth.ts";
import { createAsaasWebhookHandler } from "../_shared/asaas-webhook-handler.ts";
import { createServiceClient } from "../_shared/request-security.ts";

// `verify_jwt=false` is configured by the release owner: Asaas uses its own
// server-secret header, and this Function has no browser/CORS path.
const service = createServiceClient();
const handler = createAsaasWebhookHandler({
  authenticate: authenticateAsaasWebhook,
  service,
  // O schema gestor não é exposto no PostgREST; o wrapper public (service_role) repassa.
  applySaasEvent: (parameters) => service.rpc("eva_gestor_saas_apply_payment_event", parameters),
});

Deno.serve(handler);
