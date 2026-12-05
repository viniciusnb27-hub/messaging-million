import { gestorServe } from "../_shared/gestor/serve.ts";
import { PAYMENT_PROVIDERS } from "../_shared/gestor/payment-gateway.ts";
import { createPaymentWebhookHandler } from "../_shared/gestor/payment-webhook.ts";
import { serviceClient } from "../_shared/gestor/supabase.ts";

// verify_jwt = false fica em supabase/config.toml (frente 9): o Asaas não manda
// JWT, só o header asaas-access-token, validado aqui por organização contra o
// token do Vault (gestor_asaas_webhook_token:<org>). Sem fallback de ambiente.
let handler: ((request: Request) => Promise<Response>) | null = null;

function currentHandler() {
  handler ??= createPaymentWebhookHandler(PAYMENT_PROVIDERS.ASAAS, serviceClient());
  return handler;
}

gestorServe(async (request) => {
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
