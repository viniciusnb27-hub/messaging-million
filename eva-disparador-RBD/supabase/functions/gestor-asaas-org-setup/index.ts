// Trem GestorFlow multi-cliente: teste de conexão (Sandbox) e registro do
// webhook na conta Asaas do cliente. Regras em core.ts.
// Corpo: { organizationId, action: "test" | "register_webhook", notificationEmail? }.
// verify_jwt = true; a permissão (OWNER da organização ou admin da plataforma) é
// conferida no banco com o JWT do usuário. A chave e o token nunca saem na resposta.

import { gestorServe } from "../_shared/gestor/serve.ts";
import { errorResponse, jsonResponse, requestId } from "../_shared/gestor/http.ts";
import { authenticatedClient, serviceClient } from "../_shared/gestor/supabase.ts";
import { AsaasClient, type AsaasCredentials } from "../_shared/gestor/asaas-client.ts";
import { handleOrgSetup, type OrgSetupAccess, randomWebhookToken } from "./core.ts";

gestorServe(async (request) => {
  const id = requestId(request);
  try {
    if (request.method === "OPTIONS") return jsonResponse({ ok: true });
    if (request.method !== "POST") return jsonResponse({ error: "method_not_allowed" }, 405);
    const supabaseUrl = Deno.env.get("SUPABASE_URL");
    if (!supabaseUrl) throw new Error("Supabase não configurado.");
    const user = authenticatedClient(request);
    const service = serviceClient();
    const body = await request.json().catch(() => null);

    const result = await handleOrgSetup(
      {
        async flagEnabled() {
          const { data, error } = await service.rpc("asaas_org_setup_enabled");
          if (error) throw error;
          return data === true;
        },
        async checkAccess(organizationId) {
          const { data, error } = await user.rpc("command_asaas_setup_check", {
            input: { organizationId },
          });
          if (error) throw error;
          return data as OrgSetupAccess;
        },
        async credentials(organizationId) {
          const { data, error } = await service.rpc("asaas_credentials_for", {
            target_organization_id: organizationId,
          });
          if (error) throw error;
          const record = data as { apiKey?: unknown; environment?: unknown } | null;
          if (!record || typeof record.apiKey !== "string") return null;
          return {
            apiKey: record.apiKey,
            environment: record.environment === "PRODUCTION" ? "PRODUCTION" : "SANDBOX",
          } satisfies AsaasCredentials;
        },
        asaas: (credentials) => new AsaasClient(credentials),
        async recordTest(organizationId, ok, errorCode) {
          const { error } = await service.rpc("asaas_record_connection_test", {
            target_organization_id: organizationId,
            target_ok: ok,
            target_error_code: errorCode,
          });
          if (error) throw error;
        },
        async recordWebhook(organizationId, webhookId, token) {
          const { error } = await service.rpc("asaas_record_webhook_registration", {
            target_organization_id: organizationId,
            target_webhook_id: webhookId,
            target_webhook_token: token,
          });
          if (error) throw error;
        },
        generateToken: randomWebhookToken,
        webhookUrl: `${supabaseUrl.replace(/\/+$/, "")}/functions/v1/gestor-asaas-webhook`,
        log: (entry) => console.warn(JSON.stringify({ ...entry, requestId: id })),
      },
      body,
    );
    return jsonResponse({ ...result.body, requestId: id }, result.status);
  } catch (error) {
    return errorResponse(error, id);
  }
});
