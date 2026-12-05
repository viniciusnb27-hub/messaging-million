import { createEvent, type EventEnvelope } from "@yatta/domain";
import type { EvaConnector } from "./eva-connector.js";

/**
 * Envio de WhatsApp pela EVA (régua de cobrança e demais avisos).
 *
 * O `notification-worker` (Deno) monta o mesmo envelope em
 * `deliverWhatsAppViaEva`; este módulo é o contrato em TypeScript, usado nos
 * testes com `FakeEvaConnector` (modo FAKE, sem rede).
 */
export const EVA_WHATSAPP_EVENT_TYPE = "notification.whatsapp.requested.v1";

export interface EvaWhatsAppMessage {
  /** id de notification_messages; vira eventId e aggregateId. */
  messageId: string;
  organizationId: string;
  idempotencyKey: string;
  /** Telefone já decifrado, só em memória. */
  to: string;
  text: string;
  category: "COLLECTION" | "TRANSACTIONAL";
  templateCode?: string | null;
  /** Parcela ou entidade de origem, para correlação. */
  correlationId?: string;
}

export function buildEvaWhatsAppEvent(
  message: EvaWhatsAppMessage,
  occurredAt?: string,
): EventEnvelope {
  if (!message.to.trim()) throw new Error("Destino do WhatsApp vazio.");
  if (!message.text.trim()) throw new Error("Texto do WhatsApp vazio.");
  return createEvent({
    eventId: message.messageId,
    eventType: EVA_WHATSAPP_EVENT_TYPE,
    occurredAt,
    organizationId: message.organizationId,
    aggregateType: "NOTIFICATION_MESSAGE",
    aggregateId: message.messageId,
    correlationId: message.correlationId ?? message.messageId,
    source: "PLATFORM",
    payload: {
      idempotencyKey: message.idempotencyKey,
      to: message.to,
      text: message.text,
      category: message.category,
      templateCode: message.templateCode ?? null,
    },
  });
}

export interface EvaWhatsAppSendResult {
  provider: "EVA";
  externalId: string;
  duplicate: boolean;
}

/** Envia pela EVA uma única vez por chave de idempotência. */
export class EvaWhatsAppSender {
  private readonly sent = new Map<string, string>();

  constructor(private readonly connector: EvaConnector) {}

  async send(message: EvaWhatsAppMessage): Promise<EvaWhatsAppSendResult> {
    const existing = this.sent.get(message.idempotencyKey);
    if (existing) return { provider: "EVA", externalId: existing, duplicate: true };
    const event = buildEvaWhatsAppEvent(message);
    await this.connector.publish(event);
    this.sent.set(message.idempotencyKey, event.eventId);
    return { provider: "EVA", externalId: event.eventId, duplicate: false };
  }
}
