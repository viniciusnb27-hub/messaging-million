/**
 * Webhook do WhatsApp oficial (Cloud API da Meta): verificação e leitura do payload.
 *
 * - GET de inscrição: a Meta manda hub.mode=subscribe, hub.verify_token e hub.challenge; a
 *   resposta é o challenge quando o token bate com o segredo WHATSAPP_CLOUD_VERIFY_TOKEN.
 * - POST de evento: o corpo cru é assinado com HMAC-SHA256 usando o App Secret
 *   (WHATSAPP_CLOUD_APP_SECRET) no cabeçalho X-Hub-Signature-256 ("sha256=<hex>").
 *
 * Sem dependência de Deno: roda na Edge Function e no vitest (WebCrypto).
 */

import { hmacSha256Hex, timingSafeEqualText } from "../hash.ts";

export type OfficialInboundMessage = {
  phoneNumberId: string;
  wabaId: string | null;
  from: string;
  contactName: string | null;
  messageId: string;
  timestamp: string | null;
  type: string;
  text: string;
  mediaType: "image" | "audio" | "document" | "video" | null;
  /** Id da mídia na Meta (o download exige o token; não vira URL pública). */
  mediaId: string | null;
};

export type OfficialStatusEvent = {
  phoneNumberId: string;
  messageId: string;
  status: "sent" | "delivered" | "read" | "failed" | "deleted" | string;
  timestamp: string | null;
  recipientId: string | null;
  metaConversationId: string | null;
  conversationOrigin: string | null;
  pricing: {
    billable: boolean | null;
    pricingModel: string | null;
    category: string | null;
    type: string | null;
  } | null;
  errors: OfficialErrorDetail[];
  /** Dado opaco devolvido pela Meta: no disparo oficial, o id da mensagem no Messaging Million. */
  bizOpaqueCallbackData: string | null;
};

export type OfficialErrorDetail = { code: number | null; title: string | null };

export type OfficialTemplateStatusEvent = {
  wabaId: string | null;
  metaTemplateId: string | null;
  name: string;
  language: string | null;
  status: string;
  reason: string | null;
};

export type ParsedOfficialWebhook = {
  inbound: OfficialInboundMessage[];
  statuses: OfficialStatusEvent[];
  /** Erros fora de mensagem (ex.: conta, número), por número. */
  errors: Array<{ phoneNumberId: string | null; detail: OfficialErrorDetail }>;
  templates: OfficialTemplateStatusEvent[];
};

/** Confere X-Hub-Signature-256 contra o corpo cru, em tempo constante. */
export async function verifyMetaSignature(
  rawBody: string,
  signatureHeader: string | null | undefined,
  appSecret: string | null | undefined,
): Promise<boolean> {
  if (!appSecret || !signatureHeader) return false;
  const match = /^sha256=([0-9a-fA-F]{64})$/.exec(signatureHeader.trim());
  if (!match) return false;
  const expected = await hmacSha256Hex(appSecret, rawBody);
  return timingSafeEqualText(expected, match[1].toLowerCase());
}

/** Resposta da inscrição do webhook: o challenge quando o token confere; senão null. */
export function verifyMetaSubscription(
  params: URLSearchParams,
  verifyToken: string | null | undefined,
): string | null {
  if (!verifyToken) return null;
  if (params.get("hub.mode") !== "subscribe") return null;
  const token = params.get("hub.verify_token") ?? "";
  const challenge = params.get("hub.challenge");
  if (!challenge || !/^[\w-]{1,128}$/.test(challenge)) return null;
  return timingSafeEqualText(token, verifyToken) ? challenge : null;
}

function record(value: unknown): Record<string, unknown> {
  return value && typeof value === "object" && !Array.isArray(value)
    ? (value as Record<string, unknown>)
    : {};
}

function list(value: unknown): unknown[] {
  return Array.isArray(value) ? value : [];
}

function str(value: unknown): string | null {
  return typeof value === "string" && value ? value : null;
}

function errorDetail(value: unknown): OfficialErrorDetail {
  const row = record(value);
  return {
    code: typeof row.code === "number" ? row.code : null,
    // Só o título: a mensagem e error_data podem trazer telefone ou texto do cliente.
    title: str(row.title)?.slice(0, 200) ?? null,
  };
}

/** Texto canônico da mensagem recebida (texto, legenda, botão ou resposta de lista). */
function inboundText(message: Record<string, unknown>, type: string): string {
  if (type === "text") return str(record(message.text).body) ?? "";
  if (type === "button") return str(record(message.button).text) ?? "";
  if (type === "interactive") {
    const interactive = record(message.interactive);
    return (
      str(record(interactive.button_reply).title) ?? str(record(interactive.list_reply).title) ?? ""
    );
  }
  if (["image", "video", "document"].includes(type)) {
    return str(record(message[type]).caption) ?? "";
  }
  if (type === "reaction") return str(record(message.reaction).emoji) ?? "";
  return "";
}

export function parseMetaWebhook(payload: unknown): ParsedOfficialWebhook {
  const parsed: ParsedOfficialWebhook = { inbound: [], statuses: [], errors: [], templates: [] };
  const body = record(payload);
  if (body.object !== "whatsapp_business_account") return parsed;

  for (const entryValue of list(body.entry)) {
    const entry = record(entryValue);
    const wabaId = str(entry.id);
    for (const changeValue of list(entry.changes)) {
      const change = record(changeValue);
      const value = record(change.value);

      if (change.field === "message_template_status_update") {
        const name = str(value.message_template_name);
        const status = str(value.event);
        if (name && status) {
          parsed.templates.push({
            wabaId,
            metaTemplateId:
              value.message_template_id === undefined || value.message_template_id === null
                ? null
                : String(value.message_template_id),
            name,
            language: str(value.message_template_language),
            status: status.toUpperCase(),
            reason: str(value.reason),
          });
        }
        continue;
      }
      if (change.field !== "messages") continue;

      const phoneNumberId = str(record(value.metadata).phone_number_id);
      for (const error of list(value.errors)) {
        parsed.errors.push({ phoneNumberId, detail: errorDetail(error) });
      }
      if (!phoneNumberId) continue;

      const names = new Map<string, string>();
      for (const contactValue of list(value.contacts)) {
        const contact = record(contactValue);
        const waId = str(contact.wa_id);
        const name = str(record(contact.profile).name);
        if (waId && name) names.set(waId, name);
      }

      for (const messageValue of list(value.messages)) {
        const message = record(messageValue);
        const from = str(message.from);
        const messageId = str(message.id);
        if (!from || !messageId) continue;
        const type = str(message.type) ?? "unknown";
        const mediaType = (["image", "audio", "document", "video"] as const).find(
          (candidate) => candidate === type || (type === "voice" && candidate === "audio"),
        );
        parsed.inbound.push({
          phoneNumberId,
          wabaId,
          from,
          contactName: names.get(from) ?? null,
          messageId,
          timestamp: str(message.timestamp),
          type,
          text: inboundText(message, type),
          mediaType: mediaType ?? null,
          mediaId: mediaType ? str(record(message[type === "voice" ? "audio" : type]).id) : null,
        });
        for (const error of list(message.errors)) {
          parsed.errors.push({ phoneNumberId, detail: errorDetail(error) });
        }
      }

      for (const statusValue of list(value.statuses)) {
        const status = record(statusValue);
        const messageId = str(status.id);
        const state = str(status.status);
        if (!messageId || !state) continue;
        const conversation = record(status.conversation);
        const pricing = status.pricing === undefined ? null : record(status.pricing);
        parsed.statuses.push({
          phoneNumberId,
          messageId,
          status: state,
          timestamp: str(status.timestamp),
          recipientId: str(status.recipient_id),
          metaConversationId: str(conversation.id),
          conversationOrigin: str(record(conversation.origin).type),
          pricing: pricing
            ? {
                billable: typeof pricing.billable === "boolean" ? pricing.billable : null,
                pricingModel: str(pricing.pricing_model),
                category: str(pricing.category)?.toLowerCase() ?? null,
                type: str(pricing.type),
              }
            : null,
          errors: list(status.errors).map(errorDetail),
          bizOpaqueCallbackData: str(status.biz_opaque_callback_data),
        });
      }
    }
  }
  return parsed;
}
