// Trem GestorFlow multi-cliente: fatura mensal SaaS da Yatta (regras em core.ts).
// Só o agendador interno ou a equipe técnica (Bearer GESTOR_INTERNAL_API_HMAC_SECRET).
// Corpo: { mode?: "scheduled" | "manual", competence?: "YYYY-MM", emit?: boolean }.
// O job mensal fica registrado em gestor.platform_saas_billing_settings com
// job_enabled = false; sem pg_cron até o dono ligar.

import { gestorServe } from "../_shared/gestor/serve.ts";
import { errorResponse, jsonResponse, requestId } from "../_shared/gestor/http.ts";
import { serviceClient } from "../_shared/gestor/supabase.ts";
import { AsaasClient } from "../_shared/gestor/asaas-client.ts";
import { constantTimeEqual } from "../_shared/gestor/hmac.ts";
import {
  parseSaasBillingRequest,
  runSaasBilling,
  type SaasBillingRuntime,
  type SaasInvoiceToEmit,
} from "./core.ts";

gestorServe(async (request) => {
  const id = requestId(request);
  try {
    if (request.method !== "POST") return jsonResponse({ error: "method_not_allowed" }, 405);
    const expected = Deno.env.get("GESTOR_INTERNAL_API_HMAC_SECRET");
    if (
      !expected ||
      !constantTimeEqual(request.headers.get("authorization") ?? "", `Bearer ${expected}`)
    ) {
      return jsonResponse({ error: "Unauthorized" }, 401);
    }
    const parsed = parseSaasBillingRequest(await request.json().catch(() => ({})));
    if (!parsed) return jsonResponse({ error: "Pedido inválido." }, 400);

    const client = serviceClient();
    const summary = await runSaasBilling(
      {
        async runtime() {
          const { data, error } = await client.rpc("saas_billing_runtime");
          if (error) throw error;
          return data as SaasBillingRuntime;
        },
        async generateDue(competence) {
          const { data, error } = await client.rpc("saas_generate_due_invoices", { competence });
          if (error) throw error;
          return (data ?? {}) as Record<string, unknown>;
        },
        async invoicesToEmit(limit, excludeIds) {
          const { data, error } = await client.rpc("saas_invoices_to_emit", {
            max_rows: limit,
            exclude_ids: excludeIds,
          });
          if (error) throw error;
          return (data ?? []) as SaasInvoiceToEmit[];
        },
        async platformCredentials(billingAccountId, environment) {
          const { data, error } = await client
            .schema("public")
            .rpc("eva_billing_account_runtime_secret", {
              p_billing_account_id: billingAccountId,
              p_environment: environment,
            });
          if (error) throw error;
          const record = data as { apiKey?: unknown; environment?: unknown } | null;
          if (!record || typeof record.apiKey !== "string") {
            throw new Error("Conta Asaas da Yatta sem credencial.");
          }
          return {
            apiKey: record.apiKey,
            environment: record.environment === "production" ? "PRODUCTION" : "SANDBOX",
          };
        },
        asaas: (credentials) => new AsaasClient(credentials),
        async recordEmission(input) {
          const { error } = await client.rpc("saas_record_invoice_emission", {
            target_invoice_id: input.invoiceId,
            target_status: input.status,
            target_external_id: input.externalId ?? null,
            target_error_code: input.errorCode ?? null,
            target_asaas_customer_id: input.asaasCustomerId ?? null,
            target_payment_url: input.paymentUrl ?? null,
          });
          if (error) throw error;
        },
        async releaseInvoice(invoiceId, errorCode) {
          const { error } = await client.rpc("saas_release_invoice_emission", {
            target_invoice_id: invoiceId,
            target_error_code: errorCode,
          });
          if (error) throw error;
        },
        log: (entry) => console.warn(JSON.stringify({ ...entry, requestId: id })),
      },
      parsed,
    );
    return jsonResponse({ ...summary, requestId: id });
  } catch (error) {
    return errorResponse(error, id);
  }
});
