import { readFile } from "node:fs/promises";
import { resolve } from "node:path";
import { describe, expect, it } from "vitest";

const readProjectFile = (path: string) => readFile(resolve(process.cwd(), path), "utf8");

describe("outbound provider authority", () => {
  it("keeps a reactive reply behind the delivery authority before the provider sink", async () => {
    const [processMessage, delivery] = await Promise.all([
      readProjectFile("supabase/functions/process-message/index.ts"),
      readProjectFile("supabase/functions/_shared/messageDelivery.ts"),
    ]);

    expect(delivery).toContain("export async function assertWhatsAppDeliveryAllowed");
    expect(processMessage).toContain("assertWhatsAppDeliveryAllowed");

    const automaticTextAt = processMessage.indexOf("const sendAutomaticText");
    const deliveryAt = processMessage.indexOf(
      "const delivery = await deliverTextMessage(",
      automaticTextAt,
    );
    const trackedTextAt = delivery.indexOf("export async function deliverTextMessage");
    const guardAt = delivery.indexOf("await assertWhatsAppDeliveryAllowed", trackedTextAt);
    const providerSendAt = delivery.indexOf("result = await sendText", trackedTextAt);

    expect(deliveryAt).toBeGreaterThan(automaticTextAt);
    expect(guardAt).toBeGreaterThan(trackedTextAt);
    expect(providerSendAt).toBeGreaterThan(guardAt);
  });

  it("keeps text, media and blast provider sinks behind the persisted effect authority", async () => {
    const [manualText, manualMedia, delivery, blast, destinationGuard] = await Promise.all([
      readProjectFile("supabase/functions/send-message/index.ts"),
      readProjectFile("supabase/functions/send-media/index.ts"),
      readProjectFile("supabase/functions/_shared/messageDelivery.ts"),
      readProjectFile("supabase/functions/blast-processor/index.ts"),
      readProjectFile("supabase/migrations/20260811195600_whatsapp_outbound_destination_guard.sql"),
    ]);

    expect(manualText).toContain("deliverTextMessage");
    expect(manualText).not.toContain("sendText(");
    expect(manualMedia).toContain("deliverMediaMessage");
    expect(manualMedia).not.toContain("sendMedia(");

    const trackedTextAt = delivery.indexOf("export async function deliverTextMessage");
    expect(delivery.indexOf("await assertWhatsAppDeliveryAllowed", trackedTextAt)).toBeLessThan(
      delivery.indexOf("result = await sendText", trackedTextAt),
    );
    const trackedMediaAt = delivery.indexOf("export async function deliverMediaMessage");
    expect(delivery.indexOf("await assertWhatsAppDeliveryAllowed", trackedMediaAt)).toBeLessThan(
      delivery.indexOf("result = await sendMedia", trackedMediaAt),
    );

    expect(blast.indexOf('"eva_whatsapp_destination_reservation_valid"')).toBeLessThan(
      blast.indexOf("await sendText(device, normalizedPhone"),
    );
    expect(destinationGuard).toContain(
      "not private.eva_external_effect_allowed_internal('whatsapp', p_empresa_id)",
    );
  });

  it("keeps orchestrators and the queue planner free of provider send sinks", async () => {
    const [worker, planner] = await Promise.all([
      readProjectFile("supabase/functions/process-message-worker/index.ts"),
      readProjectFile("workers/eva-queue/src/planner.ts"),
    ]);

    for (const source of [worker, planner]) {
      expect(source).not.toContain("sendText(");
      expect(source).not.toContain("sendMedia(");
      expect(source).not.toContain("sendPresence(");
      expect(source).not.toContain("whatsappProvider.ts");
    }
    expect(worker).toContain("/functions/v1/process-message");
  });
});
