import {
  createClinicProviderCompletionWebhookHandler,
  type ClinicCompletionWebhookService,
} from "../_shared/clinic-provider-completion-webhook.ts";
import { createServiceClient } from "../_shared/request-security.ts";

// Provider callbacks authenticate their raw body with a server-only HMAC. No
// browser JWT or CORS path exists; the database RPC independently requires
// service_role and only records a receipt for an already-completed appointment.
Deno.serve(
  createClinicProviderCompletionWebhookHandler({
    service: createServiceClient() as unknown as ClinicCompletionWebhookService,
    getEnv: (name) => Deno.env.get(name),
  }),
);
