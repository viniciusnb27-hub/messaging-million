import { serve } from "https://deno.land/std@0.168.0/http/server.ts";
import { getInstanceStatus, ProviderError } from "../_shared/whatsappProvider.ts";
import { configureAuthenticatedWebhook } from "../_shared/webhookAuth.ts";
import { resumeCampaignsAfterDeviceRecovery } from "../_shared/deviceRecovery.ts";
import {
  corsHeaders as buildCorsHeaders,
  createServiceClient,
  getDeviceCredentials,
  handlePreflight,
  logEvent,
  requireOwnedRecord,
  requireUser,
} from "../_shared/request-security.ts";

serve(async (req) => {
  const corsHeaders = buildCorsHeaders(req);
  const preflight = handlePreflight(req);
  if (preflight) return preflight;

  try {
    const { device_id } = await req.json();
    if (!device_id) {
      return new Response(JSON.stringify({ error: "device_id required" }), {
        status: 400,
        headers: { ...corsHeaders, "Content-Type": "application/json" },
      });
    }

    const supabase = createServiceClient();
    const user = await requireUser(req);
    await requireOwnedRecord(supabase, "devices", device_id, user.id);

    const { data: device } = await supabase
      .from("devices")
      .select("id, provider, instance_name, status, phone_number, qr_code, pair_code")
      .eq("id", device_id)
      .single();

    if (!device) {
      return new Response(JSON.stringify({ error: "Device not found" }), {
        status: 404,
        headers: { ...corsHeaders, "Content-Type": "application/json" },
      });
    }

    const credentials = await getDeviceCredentials(supabase, device_id);
    const activeDevice = { ...device, ...credentials };
    const state = await getInstanceStatus(activeDevice);
    if (state.status === "connected") {
      const webhookUrl = `${Deno.env.get("SUPABASE_URL")}/functions/v1/${device.provider === "uazapi" ? "uazapi-webhook" : "evolution-webhook"}`;
      await configureAuthenticatedWebhook(supabase, activeDevice, webhookUrl);
      const phoneNumber = state.phone_number ?? device.phone_number;

      await supabase
        .from("devices")
        .update({
          status: "connected",
          phone_number: phoneNumber,
          qr_code: null,
          pair_code: null,
          last_connected_at: new Date().toISOString(),
        })
        .eq("id", device_id);

      await resumeCampaignsAfterDeviceRecovery(supabase, device_id);

      return new Response(
        JSON.stringify({
          status: "connected",
          phone_number: phoneNumber,
          qr_code: null,
          pair_code: null,
        }),
        {
          headers: { ...corsHeaders, "Content-Type": "application/json" },
        },
      );
    }

    const pendingStatus = device.status === "connecting" ? "connecting" : "disconnected";
    await supabase.from("devices").update({ status: pendingStatus }).eq("id", device_id);
    return new Response(
      JSON.stringify({
        status: pendingStatus,
        qr_code: device.qr_code,
        pair_code: device.pair_code,
      }),
      {
        headers: { ...corsHeaders, "Content-Type": "application/json" },
      },
    );
  } catch (error) {
    const providerError = error instanceof ProviderError ? error : null;
    logEvent("device_status_failed", {
      status: providerError?.status ?? 500,
      error_type: error instanceof Error ? error.name : typeof error,
    });
    return new Response(JSON.stringify({ error: "Não foi possível consultar o dispositivo." }), {
      status: providerError?.status ?? 500,
      headers: { ...corsHeaders, "Content-Type": "application/json" },
    });
  }
});
