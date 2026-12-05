import { timingSafeEqualText } from "../_shared/hash.ts";
import { createClient } from "https://esm.sh/@supabase/supabase-js@2.49.4";

type Action = "opportunity" | "close_sale" | "start_trial" | "convert_trial";
type Outbox = {
  id: string;
  empresa_id: string;
  lead_id: string;
  action: Action;
  idempotency_key: string;
  payload: Record<string, unknown>;
  attempts: number;
  claim_token: string | null;
};
type Lead = {
  id: string;
  empresa_id: string;
  contact_name: string;
  contact_number: string | null;
  conversation_id: string | null;
  assigned_seller_id: string | null;
  notes: string | null;
};
type Integration = {
  product_code: string | null;
  product_name: string | null;
  amount: number | null;
  quantity: number | null;
  contact_email: string | null;
  document: string | null;
  company_name: string | null;
};
type Delivery = { customer: Record<string, unknown>; result: Record<string, unknown> };

class HttpError extends Error {
  constructor(
    readonly status: number,
    readonly code: string,
    message: string,
  ) {
    super(message);
  }
}

const endpoints: Record<Action, (base: string, leadId: string) => string> = {
  opportunity: (base, id) => `${base}/api/v1/crm/opportunities/${encodeURIComponent(id)}`,
  close_sale: (base) => `${base}/api/v1/crm/sales/close`,
  start_trial: (base) => `${base}/api/v1/crm/trials/start`,
  convert_trial: (base, id) => `${base}/api/v1/crm/trials/${encodeURIComponent(id)}/convert`,
};

function env(name: string): string {
  const value = Deno.env.get(name)?.trim();
  if (!value) throw new HttpError(500, "missing_configuration", `Missing ${name}.`);
  return value;
}

function db() {
  return createClient(env("SUPABASE_URL"), env("SUPABASE_SERVICE_ROLE_KEY"));
}

function json(status: number, body: unknown): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { "content-type": "application/json; charset=utf-8" },
  });
}

async function requireInternalOrServiceRole(request: Request): Promise<void> {
  const service = db();
  const internal = request.headers.get("x-eva-internal-secret")?.trim();
  if (internal) {
    if (internal.length < 32 || internal.length > 256)
      throw new HttpError(401, "unauthorized_internal_request", "Credencial interna inválida.");
    const { data, error } = await service.rpc("verify_internal_request_secret_for_service", {
      p_secret: internal,
    });
    if (error)
      throw new HttpError(503, "internal_authentication_unavailable", "Autenticação indisponível.");
    if (data !== true)
      throw new HttpError(401, "unauthorized_internal_request", "Credencial interna inválida.");
    return;
  }

  const bearer = request.headers
    .get("authorization")
    ?.match(/^Bearer\s+(.+)$/i)?.[1]
    ?.trim();
  const serviceRole = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")?.trim();
  if (bearer && serviceRole && timingSafeEqualText(bearer, serviceRole)) return;
  throw new HttpError(401, "unauthorized_internal_request", "Credencial interna inválida.");
}

async function fetchWithTimeout(
  input: RequestInfo | URL,
  init: RequestInit,
  timeoutMs: number,
): Promise<Response> {
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), timeoutMs);
  try {
    return await fetch(input, { ...init, signal: controller.signal });
  } catch (error) {
    if (error instanceof DOMException && error.name === "AbortError")
      throw new HttpError(504, "upstream_timeout", "ERP excedeu o tempo de resposta.");
    throw error;
  } finally {
    clearTimeout(timer);
  }
}

function logEvent(event: string, context: Record<string, unknown> = {}): void {
  console.log(JSON.stringify({ event, ...context }));
}

async function erpEffectMode(service: ReturnType<typeof db>): Promise<string> {
  const { data, error } = await service.rpc("eva_external_effect_mode", { p_effect: "erp" });
  if (error || !["disabled", "allowlist", "enabled"].includes(String(data)))
    throw new HttpError(503, "external_effect_guard_unavailable", "Proteção ERP indisponível.");
  return String(data);
}

async function assertErpAllowed(service: ReturnType<typeof db>, empresaId: string): Promise<void> {
  const { data, error } = await service.rpc("eva_external_effect_allowed", {
    p_effect: "erp",
    p_empresa_id: empresaId,
  });
  if (error)
    throw new HttpError(503, "external_effect_guard_unavailable", "Proteção ERP indisponível.");
  if (data !== true) throw new HttpError(423, "external_effect_disabled", "ERP desabilitado.");
}

function cleanError(value: unknown): string {
  return (value instanceof Error ? value.message : String(value))
    .replace(/[\r\n\t]+/g, " ")
    .slice(0, 500);
}

function stringValue(value: unknown): string | null {
  return typeof value === "string" && value.trim() ? value.trim() : null;
}

function paymentFields(result: Record<string, unknown>): Record<string, string> {
  const payment =
    result.payment && typeof result.payment === "object"
      ? (result.payment as Record<string, unknown>)
      : result;
  const checkoutUrl =
    stringValue(payment.checkoutUrl) ??
    stringValue(payment.checkout_url) ??
    stringValue(payment.paymentUrl) ??
    stringValue(payment.payment_url) ??
    stringValue(result.checkoutUrl) ??
    stringValue(result.checkout_url);
  const paymentId =
    stringValue(payment.paymentId) ??
    stringValue(payment.payment_id) ??
    stringValue(payment.chargeId) ??
    stringValue(payment.charge_id);
  const paymentStatus =
    stringValue(payment.paymentStatus) ??
    stringValue(payment.payment_status) ??
    stringValue(payment.status);
  return {
    ...(checkoutUrl ? { checkout_url: checkoutUrl } : {}),
    ...(paymentId ? { payment_id: paymentId } : {}),
    ...(paymentStatus ? { payment_status: paymentStatus } : {}),
  };
}

async function serverConfig(
  service: ReturnType<typeof db>,
  empresaId: string,
  name: string,
): Promise<string> {
  const { data, error } = await service.rpc("get_crm_erp_company_config", {
    p_empresa_id: empresaId,
    requested_key: name,
  });
  if (error) throw error;
  return typeof data === "string" ? data.trim() : "";
}

async function loadContext(
  service: ReturnType<typeof db>,
  empresaId: string,
  leadId: string,
): Promise<{ lead: Lead; integration: Integration }> {
  const [{ data: lead, error: leadError }, { data: integration, error: integrationError }] =
    await Promise.all([
      service
        .from("crm_leads")
        .select(
          "id,empresa_id,contact_name,contact_number,conversation_id,assigned_seller_id,notes",
        )
        .eq("id", leadId)
        .eq("empresa_id", empresaId)
        .maybeSingle(),
      service
        .from("crm_erp_integrations")
        .select("product_code,product_name,amount,quantity,contact_email,document,company_name")
        .eq("lead_id", leadId)
        .eq("empresa_id", empresaId)
        .maybeSingle(),
    ]);
  if (leadError) throw leadError;
  if (integrationError) throw integrationError;
  if (!lead || !integration)
    throw new HttpError(409, "integration_context_missing", "Contexto comercial indisponível.");
  if (
    !integration.product_code ||
    !integration.product_name ||
    integration.amount === null ||
    integration.quantity === null ||
    integration.quantity < 1
  )
    throw new HttpError(409, "integration_product_missing", "Produto comercial indisponível.");
  return { lead: lead as Lead, integration: integration as Integration };
}

async function deliver(service: ReturnType<typeof db>, outbox: Outbox): Promise<Delivery> {
  await assertErpAllowed(service, outbox.empresa_id);
  const { lead, integration } = await loadContext(service, outbox.empresa_id, outbox.lead_id);
  const [baseUrl, apiKey, tenantId] = await Promise.all([
    serverConfig(service, outbox.empresa_id, "ERP_API_URL"),
    serverConfig(service, outbox.empresa_id, "ERP_CRM_API_KEY"),
    serverConfig(service, outbox.empresa_id, "ERP_TENANT_ID"),
  ]);
  const base = baseUrl.replace(/\/+$/, "");
  if (!base || !apiKey || !tenantId)
    throw new HttpError(503, "missing_configuration", "Integração ERP não configurada.");
  const headers = {
    "content-type": "application/json",
    "x-api-key": apiKey,
    "x-tenant-id": tenantId,
  };
  const customerResponse = await fetchWithTimeout(
    `${base}/api/v1/crm/customers/${encodeURIComponent(lead.id)}`,
    {
      method: "PUT",
      headers: { ...headers, "x-idempotency-key": `${outbox.idempotency_key}:customer` },
      body: JSON.stringify({
        externalId: lead.id,
        sourceSystem: "eva_crm",
        name: lead.contact_name,
        phone: lead.contact_number,
        email: integration.contact_email,
        document: integration.document,
        companyName: integration.company_name,
      }),
    },
    15_000,
  );
  const customer = (await customerResponse.json().catch(() => ({}))) as Record<string, unknown>;
  if (!customerResponse.ok) throw new Error(`ERP_CUSTOMER_HTTP_${customerResponse.status}`);
  const response = await fetchWithTimeout(
    endpoints[outbox.action](base, lead.id),
    {
      method: outbox.action === "opportunity" ? "PUT" : "POST",
      headers: { ...headers, "x-idempotency-key": outbox.idempotency_key },
      body: JSON.stringify(outbox.payload),
    },
    15_000,
  );
  const result = (await response.json().catch(() => ({}))) as Record<string, unknown>;
  if (!response.ok) throw new Error(`ERP_HTTP_${response.status}`);
  return { customer, result };
}

async function completeDelivery(
  service: ReturnType<typeof db>,
  outbox: Outbox,
  delivery: Delivery,
): Promise<void> {
  if (!outbox.claim_token) throw new Error("OUTBOX_CLAIM_TOKEN_MISSING");
  const payment = paymentFields(delivery.result);
  const { data, error } = await service.rpc("complete_erp_integration_outbox_delivery", {
    p_empresa_id: outbox.empresa_id,
    p_outbox_id: outbox.id,
    p_claim_token: outbox.claim_token,
    p_erp_customer_id:
      stringValue(delivery.result.customerId) ?? stringValue(delivery.customer.customerId),
    p_erp_opportunity_id: stringValue(delivery.result.opportunityId),
    p_erp_subscription_id: stringValue(delivery.result.subscriptionId),
    p_checkout_url: payment.checkout_url ?? null,
    p_payment_id: payment.payment_id ?? null,
    p_payment_status: payment.payment_status ?? null,
    p_response_metadata: { customer_upserted: true, command_http_confirmed: true },
  });
  if (error) throw error;
  if (data !== true) throw new Error("OUTBOX_COMPLETION_REJECTED");
}

async function failDelivery(
  service: ReturnType<typeof db>,
  outbox: Outbox,
  error: unknown,
): Promise<string> {
  if (!outbox.claim_token) throw new Error("OUTBOX_CLAIM_TOKEN_MISSING");
  const { data, error: rpcError } = await service.rpc("fail_erp_integration_outbox_delivery", {
    p_empresa_id: outbox.empresa_id,
    p_outbox_id: outbox.id,
    p_claim_token: outbox.claim_token,
    p_error: cleanError(error),
  });
  if (rpcError) throw rpcError;
  if (typeof data !== "string") throw new Error("OUTBOX_FAILURE_REJECTED");
  return data;
}

Deno.serve(async (request) => {
  try {
    if (request.method !== "POST")
      throw new HttpError(405, "method_not_allowed", "Método não permitido.");
    await requireInternalOrServiceRole(request);

    if (request.headers.get("x-eva-erp-outbox-enabled") !== "true") {
      return json(200, { processed: 0, outcomes: [], skipped: "erp_outbox_disabled" });
    }

    const service = db();
    if ((await erpEffectMode(service)) === "disabled") {
      return json(200, { processed: 0, outcomes: [], skipped: "external_effect_disabled" });
    }

    const workerId = crypto.randomUUID();
    const { data, error } = await service.rpc("claim_erp_integration_outbox", {
      p_limit: 1,
      p_worker_id: workerId,
    });
    if (error) throw error;

    const outcomes: Array<{ outboxId: string; status: string }> = [];
    for (const raw of data ?? []) {
      const outbox = raw as Outbox;
      try {
        const delivery = await deliver(service, outbox);
        await completeDelivery(service, outbox, delivery);
        outcomes.push({ outboxId: outbox.id, status: "delivered" });
      } catch (error) {
        const status = await failDelivery(service, outbox, error);
        outcomes.push({ outboxId: outbox.id, status });
        logEvent("erp_crm_outbox_attempt_failed", {
          empresa_id: outbox.empresa_id,
          outbox_id: outbox.id,
          action: outbox.action,
        });
      }
    }
    return json(200, { processed: outcomes.length, outcomes });
  } catch (error) {
    const status = error instanceof HttpError ? error.status : 500;
    const code = error instanceof HttpError ? error.code : "internal_error";
    logEvent("erp_crm_outbox_worker_failed", { status, code });
    return json(status, {
      error: { code, message: status < 500 ? String(error) : "Erro interno." },
    });
  }
});
