import type { SupabaseClient } from "https://esm.sh/@supabase/supabase-js@2.49.4";
import { deliverTextMessage } from "./messageDelivery.ts";
import { getDeviceCredentials } from "./request-security.ts";
import type { BillingDunningItem } from "./billing-dunning.ts";

// Sends one claimed dunning message through the same outbox, receipts and
// global WhatsApp gate as the follow-ups (source "followup": the outbox source
// list is shared by other open fronts, so this step does not change it; the
// idempotency key "billing-dunning:<id>" tells the rows apart).
// Trem 47 (F1): the ruler is the single owner of billing reminders and asks for the
// transactional 1:1 lane of F7 (reason "cobranca", origin "regua"). Without that lane (or with
// eva.whatsapp_transacional off) messageDelivery refuses exactly as before.
const TRANSACTIONAL = { reason: "cobranca", origin: "regua" } as const;

export function createBillingDunningSender(service: SupabaseClient) {
  return async (item: BillingDunningItem): Promise<void> => {
    const { data: device, error } = await service
      .from("devices")
      .select("id, provider, instance_name, status")
      .eq("id", item.deviceId)
      .maybeSingle();
    if (error || !device || device.status !== "connected") {
      throw Object.assign(new Error("device_unavailable"), { code: "device_unavailable" });
    }
    // Built as a variable (not an inline literal) so the extra `transactional` field also
    // compiles against a messageDelivery that does not know it yet.
    const context = {
      service,
      device: { ...device, ...(await getDeviceCredentials(service, device.id)) },
      conversationId: item.conversationId,
      source: "followup" as const,
      idempotencyKey: item.idempotencyKey,
      transactional: TRANSACTIONAL,
    };
    await deliverTextMessage(context, item.destination, item.body);
  };
}
