import { serve } from "https://deno.land/std@0.168.0/http/server.ts";
import { type SupabaseClient } from "https://esm.sh/@supabase/supabase-js@2.49.4";
import {
  connectInstance,
  createInstance,
  getInstanceStatus,
  ProviderError,
} from "../_shared/whatsappProvider.ts";
import { configureAuthenticatedWebhook } from "../_shared/webhookAuth.ts";
import { resumeCampaignsAfterDeviceRecovery } from "../_shared/deviceRecovery.ts";
import {
  corsHeaders as buildCorsHeaders,
  createServiceClient,
  createUserClient,
  getDeviceCredentials,
  handlePreflight,
  HttpError,
  logEvent,
  requireOwnedRecord,
} from "../_shared/request-security.ts";

async function requireDirectEvaDeviceUser(request: Request) {
  const client = createUserClient(request);
  const { data, error } = await client.auth.getUser();
  if (error || !data.user) throw new HttpError(401, "unauthorized", "Autenticação inválida.");
  const service = createServiceClient();

  const { data: activeProfile, error: profileError } = await service
    .from("profiles")
    .select("id")
    .eq("active", true)
    .or(`id.eq.${data.user.id},central_user_id.eq.${data.user.id}`)
    .limit(1)
    .maybeSingle();
  if (profileError) {
    throw new HttpError(
      503,
      "profile_authorization_unavailable",
      "Não foi possível validar o perfil ativo agora.",
    );
  }
  if (!activeProfile) {
    throw new HttpError(403, "profile_inactive", "Seu acesso à EVA está inativo.");
  }
  return data.user;
}

// UAZAPI cannot take the WhatsApp SMS code, so the activation of a Salvy-backed
// device completes on provider evidence: connected with the allocated number.
// Only the provider-reported phone counts; the stored device phone is not.
// Devices without a Salvy allocation get a no-op answer from the RPC.
async function confirmSalvyActivation(
  supabase: SupabaseClient,
  deviceId: string,
  connectedPhone: string | null | undefined,
) {
  const { data, error } = await supabase.rpc("eva_salvy_activation_confirm_connected", {
    p_device_id: deviceId,
    p_connected_phone: connectedPhone ?? null,
  });
  if (error) {
    logEvent("salvy_activation_confirm_unavailable", {
      device_id: deviceId,
      code: error.code ?? null,
    });
    return;
  }
  const receipt = data as { salvyLinked?: boolean; confirmed?: boolean; reason?: string } | null;
  if (receipt?.salvyLinked) {
    logEvent("salvy_activation_confirm", {
      device_id: deviceId,
      confirmed: receipt.confirmed === true,
      reason: receipt.reason ?? null,
    });
  }
}

serve(async (req) => {
  const corsHeaders = buildCorsHeaders(req);
  const preflight = handlePreflight(req);
  if (preflight) return preflight;
  let connectionStage = "request";

  try {
    const { device_id, phoneHint } = await req.json();
    if (!device_id) {
      return new Response(JSON.stringify({ error: "device_id required" }), {
        status: 400,
        headers: { ...corsHeaders, "Content-Type": "application/json" },
      });
    }

    const supabase = createServiceClient();
    const user = await requireDirectEvaDeviceUser(req);
    await requireOwnedRecord(supabase, "devices", device_id, user.id);

    const { data: device } = await supabase
      .from("devices")
      .select("id, provider, instance_name, status, phone_number")
      .eq("id", device_id)
      .single();

    if (!device) {
      return new Response(JSON.stringify({ error: "Device not found" }), {
        status: 404,
        headers: { ...corsHeaders, "Content-Type": "application/json" },
      });
    }

    const credentials = await getDeviceCredentials(supabase, device_id);
    let activeDevice = { ...device, ...credentials };
    let qrCode = null;
    if (device.provider === "uazapi" && !activeDevice.instance_token) {
      let created;
      try {
        connectionStage = "create_instance";
        created = await createInstance(activeDevice);
      } catch (error) {
        if (!(error instanceof ProviderError) || !/duplic|already|exist/i.test(error.raw))
          throw error;
        let parsed: any = {};
        try {
          parsed = JSON.parse(error.raw);
        } catch {
          parsed = {};
        }
        created = {
          instance_token: parsed?.token ?? parsed?.instance?.token ?? parsed?.hash ?? null,
          qr_code: null,
        };
      }
      if (!created.instance_token) throw new Error("Uazapi did not return an instance token");
      activeDevice = { ...activeDevice, instance_token: created.instance_token };
      qrCode = created.qr_code;
      connectionStage = "store_instance_token";
      const { error: credentialUpdateError } = await supabase.rpc(
        "upsert_device_credentials_for_service",
        {
          p_device_id: device_id,
          p_api_url: credentials.api_url,
          p_api_token: credentials.api_token,
          p_admin_token: credentials.admin_token,
          p_instance_token: created.instance_token,
        },
      );
      if (credentialUpdateError) throw credentialUpdateError;
      const webhookUrl = `${Deno.env.get("SUPABASE_URL")}/functions/v1/uazapi-webhook`;
      connectionStage = "configure_webhook";
      await configureAuthenticatedWebhook(supabase, activeDevice, webhookUrl);
    }

    try {
      connectionStage = "status";
      const current = await getInstanceStatus(activeDevice);
      if (current.status === "connected") {
        const webhookUrl = `${Deno.env.get("SUPABASE_URL")}/functions/v1/${activeDevice.provider === "uazapi" ? "uazapi-webhook" : "evolution-webhook"}`;
        connectionStage = "configure_webhook";
        await configureAuthenticatedWebhook(supabase, activeDevice, webhookUrl);
        connectionStage = "persist_connected";
        await supabase
          .from("devices")
          .update({
            status: "connected",
            phone_number: current.phone_number ?? device.phone_number,
            qr_code: null,
            pair_code: null,
            last_connected_at: new Date().toISOString(),
          })
          .eq("id", device_id);
        connectionStage = "confirm_salvy_activation";
        await confirmSalvyActivation(supabase, device_id, current.phone_number);
        await resumeCampaignsAfterDeviceRecovery(supabase, device_id);
        return new Response(
          JSON.stringify({
            status: "connected",
            phone_number: current.phone_number,
            qr_code: null,
            pair_code: null,
          }),
          { headers: { ...corsHeaders, "Content-Type": "application/json" } },
        );
      }
    } catch (error) {
      if (
        activeDevice.provider === "uazapi" ||
        !(error instanceof ProviderError) ||
        error.status !== 404
      )
        throw error;
      connectionStage = "create_instance";
      const created = await createInstance(activeDevice);
      qrCode = created.qr_code;
    }

    connectionStage = "connect";
    const connected = await connectInstance(
      activeDevice,
      typeof phoneHint === "string" ? phoneHint : undefined,
    );
    if (connected.status === "connected") {
      connectionStage = "persist_connected";
      await supabase
        .from("devices")
        .update({
          status: "connected",
          phone_number: connected.phone_number ?? device.phone_number,
          qr_code: null,
          pair_code: null,
          last_connected_at: new Date().toISOString(),
        })
        .eq("id", device_id);
      connectionStage = "confirm_salvy_activation";
      await confirmSalvyActivation(supabase, device_id, connected.phone_number);
      await resumeCampaignsAfterDeviceRecovery(supabase, device_id);
      return new Response(
        JSON.stringify({
          status: "connected",
          phone_number: connected.phone_number,
          qr_code: null,
          pair_code: null,
        }),
        { headers: { ...corsHeaders, "Content-Type": "application/json" } },
      );
    }
    qrCode = connected.qr_code ?? qrCode;
    const pairCode = connected.pair_code;
    const webhookUrl = `${Deno.env.get("SUPABASE_URL")}/functions/v1/${activeDevice.provider === "uazapi" ? "uazapi-webhook" : "evolution-webhook"}`;
    connectionStage = "configure_webhook";
    await configureAuthenticatedWebhook(supabase, activeDevice, webhookUrl);

    connectionStage = "persist_connecting";
    await supabase
      .from("devices")
      .update({
        status: "connecting",
        qr_code: qrCode,
        pair_code: pairCode,
      })
      .eq("id", device_id);

    return new Response(
      JSON.stringify({ status: "connecting", qr_code: qrCode, pair_code: pairCode }),
      {
        headers: { ...corsHeaders, "Content-Type": "application/json" },
      },
    );
  } catch (error) {
    const providerError = error instanceof ProviderError ? error : null;
    logEvent("device_connect_failed", {
      stage: connectionStage,
      status: providerError?.status ?? 500,
      provider_category: providerError?.category ?? null,
      provider_code: providerError?.code ?? null,
      error_type: error instanceof Error ? error.name : typeof error,
    });
    // `connectionStage` is intentionally an allow-listed operational label. It
    // lets an authorized operator distinguish a provider reconnect failure
    // from persistence/webhook setup without returning provider bodies,
    // credentials, QR contents, or tokens.
    return new Response(
      JSON.stringify({
        error: "Não foi possível conectar o dispositivo.",
        stage: connectionStage,
      }),
      {
        status: providerError?.status ?? 500,
        headers: { ...corsHeaders, "Content-Type": "application/json" },
      },
    );
  }
});
