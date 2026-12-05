import { serve } from "https://deno.land/std@0.168.0/http/server.ts";
import { disconnectInstance, ProviderError } from "../_shared/whatsappProvider.ts";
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
      .select("id, provider, instance_name")
      .eq("id", device_id)
      .single();

    if (!device) {
      return new Response(JSON.stringify({ error: "Device not found" }), {
        status: 404,
        headers: { ...corsHeaders, "Content-Type": "application/json" },
      });
    }

    const credentials = await getDeviceCredentials(supabase, device_id);
    await disconnectInstance({ ...device, ...credentials });

    // Update device status
    await supabase
      .from("devices")
      .update({
        status: "disconnected",
        phone_number: null,
        qr_code: null,
        pair_code: null,
      })
      .eq("id", device_id);

    // Historical/draining bindings remain available for inbound routing. An
    // agent is paused only when it has no other connected active binding.
    const { data: bindings } = await supabase
      .from("agent_devices")
      .select("agent_id")
      .eq("device_id", device_id)
      .eq("lifecycle", "active");
    for (const binding of bindings ?? []) {
      const { count } = await supabase
        .from("agent_devices")
        .select("device_id, devices!inner(status)", { count: "exact", head: true })
        .eq("agent_id", binding.agent_id)
        .eq("lifecycle", "active")
        .eq("devices.status", "connected")
        .neq("device_id", device_id);
      if (!count) {
        await supabase.from("agents").update({ status: "paused" }).eq("id", binding.agent_id);
      }
    }

    return new Response(JSON.stringify({ ok: true }), {
      headers: { ...corsHeaders, "Content-Type": "application/json" },
    });
  } catch (error) {
    const providerError = error instanceof ProviderError ? error : null;
    logEvent("device_disconnect_failed", {
      status: providerError?.status ?? 500,
      error_type: error instanceof Error ? error.name : typeof error,
    });
    return new Response(JSON.stringify({ error: "Não foi possível desconectar o dispositivo." }), {
      status: providerError?.status ?? 500,
      headers: { ...corsHeaders, "Content-Type": "application/json" },
    });
  }
});
