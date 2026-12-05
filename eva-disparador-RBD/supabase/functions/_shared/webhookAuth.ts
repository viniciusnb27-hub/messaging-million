import type { SupabaseClient } from "https://esm.sh/@supabase/supabase-js@2.49.4";
import { setWebhook, type WhatsAppDevice, type WebhookAuthentication } from "./whatsappProvider.ts";

type SupportedProvider = "evolution" | "uazapi";
type DeviceWithIdentity = WhatsAppDevice & {
  id: string;
  provider: SupportedProvider;
};

function randomWebhookToken(): string {
  const bytes = crypto.getRandomValues(new Uint8Array(32));
  return Array.from(bytes, (byte) => byte.toString(16).padStart(2, "0")).join("");
}

export async function configureAuthenticatedWebhook(
  service: SupabaseClient,
  device: DeviceWithIdentity,
  webhookUrl: string,
  options: { forceRotation?: boolean } = {},
): Promise<{ configured: true; rotated: boolean }> {
  if (!options.forceRotation) {
    const { data: configured, error } = await service.rpc("has_provider_webhook_auth_for_service", {
      p_device_id: device.id,
      p_provider: device.provider,
    });
    if (error) throw error;
    if (configured) return { configured: true, rotated: false };
  }

  const token = randomWebhookToken();
  const authentication: WebhookAuthentication = {
    deviceId: device.id,
    token,
    mode: device.provider === "evolution" ? "header" : "url_token",
  };

  const { error: stageError } = await service.rpc("stage_provider_webhook_auth_for_service", {
    p_device_id: device.id,
    p_provider: device.provider,
    p_token: token,
    p_mode: authentication.mode,
  });
  if (stageError) throw stageError;

  await setWebhook(device, webhookUrl, authentication);

  const { error: activateError } = await service.rpc("activate_provider_webhook_auth_for_service", {
    p_device_id: device.id,
    p_provider: device.provider,
    p_token: token,
  });
  if (activateError) throw activateError;

  return { configured: true, rotated: true };
}
