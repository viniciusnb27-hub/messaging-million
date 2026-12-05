import {
  HttpError,
  createServiceClient,
  errorResponse,
  jsonResponse,
  logEvent,
  readLimitedText,
} from "../_shared/request-security.ts";
import { verifyResendWebhookSignature } from "../_shared/email-delivery.ts";
import { type EventsClient, recordAndApplyResendEvent } from "./process.ts";

type ResendEvent = {
  type?: string;
  created_at?: string;
  data?: {
    email_id?: string;
    message_id?: string;
  };
};

const TRACKED_EVENTS = new Set([
  "email.sent",
  "email.delivered",
  "email.bounced",
  "email.complained",
  "email.opened",
  "email.clicked",
  "email.unsubscribed",
]);

function webhookSecret(): string {
  const secret = Deno.env.get("RESEND_WEBHOOK_SECRET")?.trim();
  if (!secret)
    throw new HttpError(503, "webhook_unconfigured", "Webhook de e-mail não configurado.");
  return secret;
}

function eventTimestamp(value: string | undefined): string {
  if (!value) return new Date().toISOString();
  const timestamp = new Date(value);
  return Number.isNaN(timestamp.getTime()) ? new Date().toISOString() : timestamp.toISOString();
}

// Falha de escrita precisa subir: o webhook devolve 5xx e o Resend reenvia o evento.
function mustWrite(result: { error: { message?: string } | null }) {
  if (result.error)
    throw new Error(`resend_webhook_write_failed:${result.error.message ?? "unknown"}`);
}

async function updateDeliveryForEvent(
  service: ReturnType<typeof createServiceClient>,
  event: ResendEvent,
  outbox: {
    id: string;
    user_id: string;
    recipient_email: string;
    recipient_id: string | null;
    campaign_id: string | null;
  },
) {
  const type = event.type;
  if (type === "email.clicked") {
    // Origem EMAIL do lead (atrás da flag eva.origem_canal_disparo_email, na RPC). Falha aqui
    // não pode perder o evento de entrega já gravado.
    const { error } = await service.rpc("eva_origin_register_email_click", {
      p_campaign_id: outbox.campaign_id,
      p_recipient_id: outbox.recipient_id,
      p_email: outbox.recipient_email,
    });
    if (error) logEvent("resend_webhook_origin_failed", { outbox_id: outbox.id });
    return;
  }
  if (type === "email.delivered") {
    mustWrite(
      await service
        .from("email_delivery_outbox")
        .update({
          status: "delivered",
          delivered_at: eventTimestamp(event.created_at),
          provider_category: "delivered",
        })
        .eq("id", outbox.id)
        .in("status", ["accepted", "sending"]),
    );
    if (outbox.recipient_id) {
      mustWrite(
        await service
          .from("email_campaign_recipients")
          .update({ status: "delivered" })
          .eq("id", outbox.recipient_id),
      );
    }
    return;
  }
  if (type === "email.bounced" || type === "email.complained") {
    const status = type === "email.bounced" ? "bounced" : "complained";
    const reason = type === "email.bounced" ? "bounce" : "complaint";
    mustWrite(
      await service
        .from("email_delivery_outbox")
        .update({
          status,
          provider_category: reason,
          last_error: "O provedor bloqueou novos envios para este endereço.",
        })
        .eq("id", outbox.id)
        .in("status", ["accepted", "sending", "delivered", "delivery_unknown", "failed"]),
    );
    if (outbox.recipient_id) {
      mustWrite(
        await service
          .from("email_campaign_recipients")
          .update({ status })
          .eq("id", outbox.recipient_id),
      );
    }
    mustWrite(
      await service
        .from("email_suppressions")
        .upsert(
          { user_id: outbox.user_id, email: outbox.recipient_email, reason },
          { onConflict: "user_id,email", ignoreDuplicates: true },
        ),
    );
    mustWrite(
      await service
        .from("email_subscriptions")
        .update({ status: "suppressed" })
        .eq("user_id", outbox.user_id)
        .eq("email", outbox.recipient_email),
    );
  }
}

Deno.serve(async (request) => {
  if (request.method !== "POST")
    return jsonResponse(request, 405, { error: { code: "method_not_allowed" } });
  try {
    const raw = await readLimitedText(request);
    const valid = await verifyResendWebhookSignature(raw, request.headers, webhookSecret());
    if (!valid) return jsonResponse(request, 401, { error: { code: "invalid_webhook" } });
    const event = JSON.parse(raw) as ResendEvent;
    const eventId = request.headers.get("svix-id")?.trim();
    const providerMessageId = event.data?.email_id?.trim();
    if (!eventId || !providerMessageId || !event.type || !TRACKED_EVENTS.has(event.type)) {
      return jsonResponse(request, 202, { accepted: false, reason: "event_not_tracked" });
    }

    const service = createServiceClient();
    const { data: outbox, error: outboxError } = await service
      .from("email_delivery_outbox")
      .select("id, user_id, recipient_email, recipient_id, campaign_id")
      .eq("provider_message_id", providerMessageId)
      .maybeSingle();
    if (outboxError) throw outboxError;
    if (!outbox)
      return jsonResponse(request, 202, { accepted: false, reason: "delivery_not_found" });

    const outcome = await recordAndApplyResendEvent(
      service as unknown as EventsClient,
      {
        outbox_id: outbox.id,
        provider_event_id: eventId,
        event_type: event.type,
        occurred_at: eventTimestamp(event.created_at),
        detail: { provider_message_id: providerMessageId },
      },
      () => updateDeliveryForEvent(service, event, outbox),
      logEvent,
    );
    if (outcome === "duplicate") return jsonResponse(request, 200, { duplicate: true });
    logEvent("resend_webhook_processed", { event_type: event.type, outbox_id: outbox.id });
    return jsonResponse(request, 200, { accepted: true });
  } catch (error) {
    logEvent("resend_webhook_failed", {
      error_type: error instanceof Error ? error.name : typeof error,
    });
    return errorResponse(request, error);
  }
});
