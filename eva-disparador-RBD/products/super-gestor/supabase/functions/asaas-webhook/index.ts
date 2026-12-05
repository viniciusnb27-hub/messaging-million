import { AsaasClient } from "../_shared/asaas-client.ts";
import {
  createAsaasWebhookHandler,
  supabaseAsaasWebhookDependencies,
} from "../_shared/asaas-webhook.ts";
import { serviceClient } from "../_shared/supabase.ts";

// verify_jwt = false fica em supabase/config.toml (frente 9): o Asaas não manda
// JWT, só o header asaas-access-token, validado aqui por organização.
let handler: ((request: Request) => Promise<Response>) | null = null;

function currentHandler() {
  handler ??= createAsaasWebhookHandler(
    supabaseAsaasWebhookDependencies(serviceClient(), Deno.env, {
      // GET /payments/{id} com o cliente Asaas existente, antes de gravar o evento.
      asaasClient: (credentials) => new AsaasClient(credentials),
    }),
  );
  return handler;
}

Deno.serve(async (request) => {
  try {
    return await currentHandler()(request);
  } catch {
    // Configuração ausente (SUPABASE_URL/SERVICE_ROLE): sem detalhes na resposta.
    return new Response(JSON.stringify({ error: "webhook_unavailable" }), {
      status: 503,
      headers: { "content-type": "application/json", "cache-control": "no-store" },
    });
  }
});
