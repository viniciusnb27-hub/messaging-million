import { describe, expect, it } from "vitest";
import { FakeEvaConnector } from "../src/eva-connector.js";
import {
  EVA_WHATSAPP_EVENT_TYPE,
  EvaWhatsAppSender,
  buildEvaWhatsAppEvent,
  type EvaWhatsAppMessage,
} from "../src/eva-whatsapp.js";

const message: EvaWhatsAppMessage = {
  messageId: "0b9d3c55-8c86-4c43-9a43-2a0f3c1b7e01",
  organizationId: "5f3a1d2e-6b7c-4d8e-9f01-23456789abcd",
  idempotencyKey: "collection:7c1e2d3f-1111-4222-8333-444455556666:D_0:WHATSAPP",
  to: "+5511999990000",
  text: "Olá, Maria! A parcela 1 de 24 vence hoje. Segunda via: https://cliente.exemplo.test/segunda-via",
  category: "COLLECTION",
  templateCode: "COLLECTION_DUE_TODAY",
  correlationId: "7c1e2d3f-1111-4222-8333-444455556666",
};

describe("WhatsApp pela EVA (modo FAKE)", () => {
  it("monta o envelope de evento da EVA", () => {
    const event = buildEvaWhatsAppEvent(message, "2026-11-10T13:00:00.000Z");
    expect(event).toMatchObject({
      eventId: message.messageId,
      eventType: EVA_WHATSAPP_EVENT_TYPE,
      version: 1,
      source: "PLATFORM",
      aggregateType: "NOTIFICATION_MESSAGE",
      correlationId: message.correlationId,
      payload: { to: message.to, category: "COLLECTION", templateCode: "COLLECTION_DUE_TODAY" },
    });
  });

  it("publica uma vez por chave de idempotência", async () => {
    const connector = new FakeEvaConnector();
    const sender = new EvaWhatsAppSender(connector);
    const first = await sender.send(message);
    const second = await sender.send(message);
    expect(first.duplicate).toBe(false);
    expect(second).toEqual({ provider: "EVA", externalId: first.externalId, duplicate: true });
    expect(connector.published).toHaveLength(1);
    expect(connector.published[0].payload.text).toContain("/segunda-via");
  });

  it("recusa destino ou texto vazio", () => {
    expect(() => buildEvaWhatsAppEvent({ ...message, to: " " })).toThrow();
    expect(() => buildEvaWhatsAppEvent({ ...message, text: "" })).toThrow();
  });
});
