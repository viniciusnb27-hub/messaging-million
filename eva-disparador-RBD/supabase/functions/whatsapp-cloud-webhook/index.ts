// Webhook do WhatsApp oficial (WhatsApp Cloud API da Meta).
//
// GET: inscrição do webhook (hub.verify_token = segredo WHATSAPP_CLOUD_VERIFY_TOKEN).
// POST: confere X-Hub-Signature-256 com o segredo WHATSAPP_CLOUD_APP_SECRET antes de ler o
// corpo. Mensagem recebida entra na mesma conversa e no mesmo histórico da Eva
// (dispatchInboundMessage, conversa por cliente); status de entrega atualiza o outbox e grava o
// custo estimado; erros vão para a auditoria do canal; status de template atualiza a lista.
//
// Flag eva.whatsapp_cloud desligada (padrão): responde 200 para a Meta e não grava nada.
import type { SupabaseClient } from "https://esm.sh/@supabase/supabase-js@2.49.4";
import { serve } from "https://deno.land/std@0.168.0/http/server.ts";
import { dispatchInboundMessage } from "../_shared/inbound.ts";
import { adsEnv } from "../_shared/ads-credentials.ts";
import { canonicalPhone } from "../_shared/phone.ts";
import { receiptDecisionFromMessage } from "../_shared/outbound-receipt.ts";
import {
  forwardMetaWebhook,
  messagingMillionConfigFromEnv,
} from "../_shared/providers/messaging-million.ts";
import {
  parseMetaWebhook,
  verifyMetaSignature,
  verifyMetaSubscription,
  type OfficialErrorDetail,
} from "../_shared/providers/whatsapp-meta-cloud-webhook.ts";
import {
  createServiceClient,
  errorResponse,
  HttpError,
  logEvent,
  readLimitedText,
} from "../_shared/request-security.ts";

const responseHeaders = { "Content-Type": "application/json; charset=utf-8" };
type ServiceClient = SupabaseClient;

type OfficialTarget = {
  deviceId: string;
  empresaId: string;
  instanceName: string;
  enabled: boolean;
};

function json(status: number, body: unknown) {
  return new Response(JSON.stringify(body), { status, headers: responseHeaders });
}

async function resolveTarget(
  supabase: ServiceClient,
  cache: Map<string, OfficialTarget | null>,
  phoneNumberId: string,
): Promise<OfficialTarget | null> {
  if (cache.has(phoneNumberId)) return cache.get(phoneNumberId) ?? null;
  const { data, error } = await supabase.rpc("eva_whatsapp_official_resolve", {
    p_phone_number_id: phoneNumberId,
  });
  if (error) throw error;
  const row = data && typeof data === "object" ? (data as Record<string, unknown>) : null;
  const target =
    row && typeof row.deviceId === "string" && typeof row.empresaId === "string"
      ? {
          deviceId: row.deviceId,
          empresaId: row.empresaId,
          instanceName: String(row.instanceName ?? phoneNumberId),
          enabled: row.enabled === true,
        }
      : null;
  cache.set(phoneNumberId, target);
  return target;
}

async function auditFailure(
  supabase: ServiceClient,
  target: OfficialTarget,
  action: string,
  errors: OfficialErrorDetail[],
) {
  // Só código e título da Meta: nada de telefone ou texto do cliente.
  const { error } = await supabase.from("channel_audit_logs").insert({
    empresa_id: target.empresaId,
    action,
    subject_type: "device",
    subject_id: target.deviceId,
    metadata: { provider: "meta_cloud", errors: errors.slice(0, 10) },
  });
  if (error) throw error;
}

function epochToIso(value: string | null): string | null {
  const seconds = Number(value);
  return Number.isFinite(seconds) && seconds > 0 ? new Date(seconds * 1000).toISOString() : null;
}

const WEBHOOK_SECRET_NAMES = ["WHATSAPP_CLOUD_VERIFY_TOKEN", "WHATSAPP_CLOUD_APP_SECRET"] as const;
const UUID_PATTERN = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

/**
 * Segredos dos apps da Meta. Com várias BMs, cada uma costuma ter o próprio app: além do
 * WHATSAPP_CLOUD_APP_SECRET de sempre, WHATSAPP_CLOUD_APP_SECRETS (separados por vírgula).
 */
function appSecretsFrom(primary: string | null | undefined): string[] {
  const extra = (Deno.env.get("WHATSAPP_CLOUD_APP_SECRETS") ?? "")
    .split(",")
    .map((value) => value.trim())
    .filter(Boolean);
  return [...new Set([primary?.trim() ?? "", ...extra].filter(Boolean))];
}

/** Só confirma à Meta depois que o MM recebeu o recibo; a Meta pode repetir uma falha transitória. */
async function forwardToMessagingMillion(rawBody: string, signature: string) {
  let config = null;
  try {
    config = messagingMillionConfigFromEnv((name) => Deno.env.get(name));
  } catch {
    throw new HttpError(503, "messaging_million_not_configured", "Repasse indisponível.");
  }
  if (!config) {
    // Sem integração MM configurada, este continua sendo o webhook legado da Eva.
    if (Deno.env.get("MESSAGING_MILLION_URL") || Deno.env.get("MESSAGING_MILLION_API_KEY")) {
      throw new HttpError(503, "messaging_million_not_configured", "Repasse indisponível.");
    }
    return;
  }
  const forwarded = await forwardMetaWebhook(config, rawBody, signature);
  if (!forwarded) {
    logEvent("whatsapp_cloud_webhook_forward_failed", {
      message:
        "Não consegui repassar o recibo ao Messaging Million; a Meta deve repetir a entrega.",
      code: "whatsapp_cloud_webhook_forward_failed",
    });
    throw new HttpError(503, "messaging_million_unavailable", "Repasse indisponível.");
  }
}

serve(async (req) => {
  try {
    if (req.method === "GET") {
      const { env } = await adsEnv({ empresaId: null, names: WEBHOOK_SECRET_NAMES });
      const challenge = verifyMetaSubscription(
        new URL(req.url).searchParams,
        env("WHATSAPP_CLOUD_VERIFY_TOKEN"),
      );
      if (!challenge) throw new HttpError(403, "verification_failed", "Verification failed.");
      return new Response(challenge, { status: 200, headers: { "Content-Type": "text/plain" } });
    }
    if (req.method !== "POST") {
      throw new HttpError(405, "method_not_allowed", "Method not allowed.");
    }

    // Segredo salvo em Integrações → Anúncios (uma única empresa) ou a env var de sempre, mais
    // os segredos dos apps das outras BMs.
    const appSecrets = appSecretsFrom(
      (await adsEnv({ empresaId: null, names: WEBHOOK_SECRET_NAMES })).env(
        "WHATSAPP_CLOUD_APP_SECRET",
      ),
    );
    if (appSecrets.length === 0) {
      throw new HttpError(503, "official_whatsapp_not_configured", "Webhook not configured.");
    }
    const rawBody = await readLimitedText(req);
    const signature = req.headers.get("x-hub-signature-256");
    let signed = false;
    for (const appSecret of appSecrets) {
      if (await verifyMetaSignature(rawBody, signature, appSecret)) {
        signed = true;
        break;
      }
    }
    if (!signed || !signature) throw new HttpError(401, "invalid_signature", "Invalid signature.");
    await forwardToMessagingMillion(rawBody, signature);

    let payload: unknown;
    try {
      payload = JSON.parse(rawBody);
    } catch {
      throw new HttpError(400, "invalid_json", "Webhook payload is not valid JSON.");
    }
    const parsed = parseMetaWebhook(payload);
    const supabase: ServiceClient = createServiceClient();
    const targets = new Map<string, OfficialTarget | null>();
    const counts = {
      inbound: 0,
      statuses: 0,
      costs: 0,
      errors: 0,
      templates: 0,
      ignored: 0,
      blast: 0,
    };

    for (const message of parsed.inbound) {
      const target = await resolveTarget(supabase, targets, message.phoneNumberId);
      if (!target?.enabled) {
        counts.ignored += 1;
        continue;
      }
      const contactNumber = canonicalPhone(message.from);
      const { error: windowError } = await supabase.rpc("eva_whatsapp_official_record_inbound", {
        p_device_id: target.deviceId,
        p_contact_number: contactNumber,
        p_received_at: epochToIso(message.timestamp),
      });
      if (windowError) throw windowError;
      await dispatchInboundMessage({
        supabase,
        device: { id: target.deviceId, instance_name: target.instanceName },
        instanceName: target.instanceName,
        contactNumber,
        contactName: message.contactName || contactNumber,
        content: message.text || (message.mediaType ? `[${message.mediaType} recebido]` : ""),
        externalMessageId: message.messageId,
        // A mídia da Meta só baixa com o token; não vira URL guardada.
        mediaUrl: null,
        mediaType: message.mediaType,
        logSource: "whatsapp_cloud_webhook",
      });
      counts.inbound += 1;
    }

    for (const status of parsed.statuses) {
      // Disparo oficial: o id da mensagem no Messaging Million volta no dado opaco. Atualiza o
      // contato da campanha (só avança; a RPC ignora id que não é de campanha).
      if (status.bizOpaqueCallbackData && UUID_PATTERN.test(status.bizOpaqueCallbackData)) {
        const firstError = status.errors[0];
        const { data, error } = await supabase.rpc("eva_blast_official_record_status", {
          p_message_id: status.bizOpaqueCallbackData,
          p_status: status.status,
          p_error: firstError ? `${firstError.code ?? ""} ${firstError.title ?? ""}`.trim() : null,
        });
        // Sem a migration (função inexistente), segue como antes.
        if (error && (error as { code?: string }).code !== "PGRST202") throw error;
        counts.blast += Number(data ?? 0);
      }
      const target = await resolveTarget(supabase, targets, status.phoneNumberId);
      if (!target?.enabled) {
        counts.ignored += 1;
        continue;
      }
      const receipt = receiptDecisionFromMessage({ status: status.status });
      if (receipt) {
        const { error } = await supabase
          .from("message_delivery_outbox")
          .update({
            status: receipt.status,
            [receipt.timestampColumn]: new Date().toISOString(),
            updated_at: new Date().toISOString(),
          })
          .eq("device_id", target.deviceId)
          .eq("provider_message_id", status.messageId)
          .in("status", receipt.allowedCurrentStatuses);
        if (error) throw error;
      }
      if (status.pricing) {
        const { data, error } = await supabase.rpc("eva_whatsapp_official_record_cost", {
          p_device_id: target.deviceId,
          p_provider_message_id: status.messageId,
          p_category: status.pricing.category,
          p_billable: status.pricing.billable,
          p_pricing_model: status.pricing.pricingModel,
          p_meta_conversation_id: status.metaConversationId,
        });
        if (error) throw error;
        if ((data as { recorded?: boolean } | null)?.recorded) counts.costs += 1;
      }
      if (status.status === "failed" || status.errors.length > 0) {
        await auditFailure(supabase, target, "whatsapp_official_delivery_failed", status.errors);
        counts.errors += 1;
      }
      counts.statuses += 1;
    }

    for (const failure of parsed.errors) {
      const target = failure.phoneNumberId
        ? await resolveTarget(supabase, targets, failure.phoneNumberId)
        : null;
      if (!target?.enabled) {
        counts.ignored += 1;
        continue;
      }
      await auditFailure(supabase, target, "whatsapp_official_webhook_error", [failure.detail]);
      counts.errors += 1;
    }

    for (const template of parsed.templates) {
      if (!template.wabaId) continue;
      // A função só atualiza empresa com a flag ligada.
      const { data, error } = await supabase.rpc("eva_whatsapp_official_template_status", {
        p_waba_id: template.wabaId,
        p_name: template.name,
        p_language: template.language,
        p_status: template.status,
        p_reason: template.reason,
        p_meta_template_id: template.metaTemplateId,
      });
      if (error) throw error;
      counts.templates += Number(data ?? 0);
    }

    logEvent("whatsapp_cloud_webhook_processed", counts);
    return json(200, { ok: true, ...counts });
  } catch (error) {
    logEvent("whatsapp_cloud_webhook_rejected", {
      error_type: error instanceof Error ? error.name : typeof error,
      error_code: error instanceof HttpError ? error.code : null,
    });
    return errorResponse(req, error);
  }
});
