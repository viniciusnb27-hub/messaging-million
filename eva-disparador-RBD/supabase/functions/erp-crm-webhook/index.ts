import { hmacSha256Hex, timingSafeEqualText } from "../_shared/hash.ts";
import {
  createServiceClient,
  errorResponse,
  handlePreflight,
  HttpError,
  jsonResponse,
  logEvent,
  z,
} from "../_shared/request-security.ts";

const eventSchema = z
  .object({
    eventId: z.string().min(8).max(200),
    externalLeadId: z.string().uuid(),
    status: z.enum([
      "sale_pending_approval",
      "sold_pending_payment",
      "trial_active",
      "trial_consumed",
      "won",
      "lost",
      "cancelled",
    ]),
    customerId: z.string().max(200).optional(),
    opportunityId: z.string().max(200).optional(),
    subscriptionId: z.string().max(200).optional(),
    paymentConfirmedAt: z.string().datetime({ offset: true }).optional(),
    paymentId: z.string().max(200).optional(),
    paymentStatus: z.string().max(80).optional(),
    checkoutUrl: z.string().url().max(2048).optional(),
    paymentCreatedAt: z.string().datetime({ offset: true }).optional(),
  })
  .superRefine((event, context) => {
    if (event.status === "won" && !event.paymentConfirmedAt) {
      context.addIssue({
        code: z.ZodIssueCode.custom,
        message: "paymentConfirmedAt is required to activate a sale.",
      });
    }
  });

const stageByStatus: Record<string, string> = {
  sale_pending_approval: "Aguardando ERP",
  sold_pending_payment: "Aguardando pagamento",
  trial_active: "Trial ativo",
  trial_consumed: "Conversão / fechamento",
  won: "Ativo / ganho",
  lost: "Perdido / cancelado",
  cancelled: "Perdido / cancelado",
};

async function webhookSecret(db: ReturnType<typeof createServiceClient>): Promise<string> {
  const fromEnvironment = Deno.env.get("ERP_CRM_WEBHOOK_SECRET")?.trim();
  if (fromEnvironment) return fromEnvironment;
  const { data, error } = await db.rpc("get_crm_erp_server_config", {
    requested_key: "ERP_CRM_WEBHOOK_SECRET",
  });
  if (error) throw error;
  return typeof data === "string" ? data.trim() : "";
}

Deno.serve(async (request) => {
  const preflight = handlePreflight(request);
  if (preflight) return preflight;
  try {
    if (request.method !== "POST")
      throw new HttpError(405, "method_not_allowed", "Método não permitido.");
    const timestamp = request.headers.get("x-erp-timestamp") ?? "";
    const signature = (request.headers.get("x-erp-signature") ?? "").replace(/^sha256=/, "");
    const time = Number(timestamp);
    if (!Number.isFinite(time) || Math.abs(Date.now() - time * 1000) > 300_000) {
      throw new HttpError(401, "stale_signature", "Assinatura expirada.");
    }
    const raw = await request.text();
    if (new TextEncoder().encode(raw).byteLength > 65_536)
      throw new HttpError(413, "payload_too_large", "Payload excede o limite.");
    const db = createServiceClient();
    const secret = await webhookSecret(db);
    if (!secret) throw new HttpError(500, "missing_configuration", "Webhook ERP não configurado.");
    const expected = await hmacSha256Hex(secret, `${timestamp}.${raw}`);
    if (!timingSafeEqualText(signature.toLowerCase(), expected))
      throw new HttpError(401, "invalid_signature", "Assinatura inválida.");
    const parsed = eventSchema.safeParse(JSON.parse(raw));
    if (!parsed.success) throw new HttpError(400, "invalid_payload", "Evento inválido.");
    const event = parsed.data;
    const { data: lead } = await db
      .from("crm_leads")
      .select("id,pipeline_id")
      .eq("id", event.externalLeadId)
      .maybeSingle();
    if (!lead) throw new HttpError(404, "lead_not_found", "Lead não encontrado.");
    const { error: replayError } = await db.from("erp_webhook_events").insert({
      event_id: event.eventId,
      lead_id: event.externalLeadId,
      event_status: event.status,
    });
    if (replayError?.code === "23505")
      return jsonResponse(request, 200, {
        accepted: true,
        eventId: event.eventId,
        idempotent: true,
      });
    if (replayError) throw replayError;
    const normalized = event.status === "trial_consumed" ? "conversion_pending" : event.status;
    await db.from("crm_erp_integrations").upsert({
      lead_id: lead.id,
      status: normalized,
      erp_customer_id: event.customerId ?? null,
      erp_opportunity_id: event.opportunityId ?? null,
      erp_subscription_id: event.subscriptionId ?? null,
      payment_confirmed_at: event.paymentConfirmedAt ?? null,
      ...(event.paymentId ? { payment_id: event.paymentId } : {}),
      ...(event.paymentStatus
        ? { payment_status: event.paymentStatus }
        : event.status === "won"
          ? { payment_status: "confirmed" }
          : {}),
      ...(event.checkoutUrl ? { checkout_url: event.checkoutUrl } : {}),
      ...(event.paymentCreatedAt ? { payment_created_at: event.paymentCreatedAt } : {}),
      last_error: null,
      last_synced_at: new Date().toISOString(),
    });
    await db
      .from("crm_leads")
      .update({ erp_sync_status: normalized, erp_last_error: null })
      .eq("id", lead.id);
    const { data: stage } = await db
      .from("pipeline_stages")
      .select("id")
      .eq("pipeline_id", lead.pipeline_id)
      .eq("name", stageByStatus[event.status])
      .maybeSingle();
    if (stage) await db.from("crm_leads").update({ stage_id: stage.id }).eq("id", lead.id);
    logEvent("erp_crm_webhook_applied", {
      event_id: event.eventId,
      lead_id: lead.id,
      status: event.status,
    });
    return jsonResponse(request, 200, { accepted: true, eventId: event.eventId });
  } catch (error) {
    return errorResponse(request, error);
  }
});
