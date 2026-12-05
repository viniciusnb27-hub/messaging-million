import { serve } from "https://deno.land/std@0.168.0/http/server.ts";
import { type SupabaseClient } from "https://esm.sh/@supabase/supabase-js@2.49.4";
import { configureAuthenticatedWebhook } from "../_shared/webhookAuth.ts";
import {
  corsHeaders as buildCorsHeaders,
  createServiceClient,
  fetchWithTimeout,
  getDeviceCredentials,
  handlePreflight,
  logEvent,
  requireDeviceEmpresaAccess,
} from "../_shared/request-security.ts";
import { canonicalPhone } from "../_shared/phone.ts";

type UazapiWebhook = {
  enabled?: boolean;
  url?: string;
  events?: string[];
};

type UazapiWebhookError = {
  created?: string;
  event?: string;
  status_code?: number;
  attempts?: number;
  error?: string;
  payload?: unknown;
};

type RecoveryResult = {
  status: "none" | "already_processed" | "recovered";
  provider_status?: number;
};

type ServiceClient = SupabaseClient<any, "public", any>;

function payloadShape(value: unknown): Record<string, unknown> {
  if (!value || typeof value !== "object") return { type: typeof value };
  const record = value as Record<string, unknown>;
  const data = record.data;
  const message = record.message;
  const messages = record.messages;
  const messageRecord =
    message && !Array.isArray(message) && typeof message === "object"
      ? (message as Record<string, unknown>)
      : null;
  return {
    top_level_keys: Object.keys(record).sort(),
    data_type: Array.isArray(data) ? "array" : typeof data,
    data_keys:
      data && !Array.isArray(data) && typeof data === "object"
        ? Object.keys(data as Record<string, unknown>).sort()
        : [],
    message_type: Array.isArray(message) ? "array" : typeof message,
    message_keys:
      message && !Array.isArray(message) && typeof message === "object"
        ? Object.keys(message as Record<string, unknown>).sort()
        : [],
    messages_type: Array.isArray(messages) ? "array" : typeof messages,
    message_field_types: messageRecord
      ? Object.fromEntries(
          ["chatid", "fromMe", "messageid", "messageType", "text", "content", "senderName"].map(
            (key) => [key, Array.isArray(messageRecord[key]) ? "array" : typeof messageRecord[key]],
          ),
        )
      : {},
  };
}

function providerBaseUrl(value: unknown): string {
  let raw = String(value ?? "")
    .trim()
    .replace(/\/+$/, "");
  if (!/^https?:\/\//i.test(raw)) raw = `https://${raw}`;
  return raw;
}

async function readUazapiJson(
  activeDevice: { api_url: string | null; instance_token: string | null },
  path: string,
): Promise<unknown> {
  if (!activeDevice.api_url || !activeDevice.instance_token) {
    throw new Error("UAZAPI credentials are incomplete");
  }
  const response = await fetchWithTimeout(
    `${providerBaseUrl(activeDevice.api_url)}${path}`,
    {
      headers: { token: activeDevice.instance_token },
    },
    15_000,
  );
  if (!response.ok) throw new Error(`UAZAPI ${path} returned ${response.status}`);
  return response.json();
}

async function validateUazapiWebhook(
  supabase: ServiceClient,
  deviceId: string,
  expectedUrl: string,
  webhook: UazapiWebhook,
): Promise<boolean> {
  if (!webhook.enabled || !webhook.url) return false;
  const events = new Set(webhook.events ?? []);
  if (!events.has("messages") || !events.has("messages_update")) return false;

  let configuredUrl: URL;
  try {
    configuredUrl = new URL(webhook.url);
  } catch {
    return false;
  }
  const expected = new URL(expectedUrl);
  if (
    `${configuredUrl.origin}${configuredUrl.pathname}` !== `${expected.origin}${expected.pathname}`
  ) {
    return false;
  }
  if (configuredUrl.searchParams.get("device_id") !== deviceId) return false;
  const token = configuredUrl.searchParams.get("token");
  if (!token) return false;

  const { data: valid, error } = await supabase.rpc("verify_provider_webhook_auth_for_service", {
    p_device_id: deviceId,
    p_provider: "uazapi",
    p_token: token,
  });
  if (error) throw error;
  return valid === true;
}

async function inspectUazapiWebhook(
  supabase: ServiceClient,
  activeDevice: { api_url: string | null; instance_token: string | null },
  deviceId: string,
  expectedUrl: string,
) {
  const raw = await readUazapiJson(activeDevice, "/webhook");
  const webhooks = Array.isArray(raw) ? (raw as UazapiWebhook[]) : [];
  for (const webhook of webhooks) {
    if (await validateUazapiWebhook(supabase, deviceId, expectedUrl, webhook)) {
      return { valid: true, webhook };
    }
  }
  return { valid: false, webhook: webhooks[0] ?? null };
}

async function recoverLatestInboundFailure(
  supabase: ServiceClient,
  deviceId: string,
  webhook: UazapiWebhook | null,
  failures: UazapiWebhookError[],
): Promise<RecoveryResult> {
  if (!webhook?.url) return { status: "none" };
  const cutoff = Date.now() - 2 * 60 * 60 * 1000;
  const candidate = [...failures]
    .filter((entry) => {
      if (entry.event !== "messages" || !entry.created || !entry.payload) return false;
      const createdAt = Date.parse(entry.created);
      if (!Number.isFinite(createdAt) || createdAt < cutoff) return false;
      const payload = entry.payload as Record<string, unknown>;
      const message = payload.message;
      if (!message || Array.isArray(message) || typeof message !== "object") return false;
      const record = message as Record<string, unknown>;
      return (
        record.fromMe !== true && record.isGroup !== true && typeof record.messageid === "string"
      );
    })
    .sort((left, right) => Date.parse(right.created ?? "") - Date.parse(left.created ?? ""))[0];
  if (!candidate?.payload) return { status: "none" };

  const message = (candidate.payload as Record<string, unknown>).message as Record<string, unknown>;
  const externalMessageId = String(message.messageid);
  const rawJid = typeof message.chatid === "string" ? message.chatid : "";
  const contactNumber = canonicalPhone(rawJid);
  if (!contactNumber) return { status: "none" };
  const { data: existing, error: existingError } = await supabase
    .from("messages")
    .select("id, conversation_id")
    .eq("source_device_id", deviceId)
    .eq("role", "user")
    .eq("evolution_message_id", externalMessageId)
    .maybeSingle();
  if (existingError) throw existingError;
  if (existing) {
    const { data: conversation, error: conversationError } = await supabase
      .from("conversations")
      .select("device_id, contact_number")
      .eq("id", existing.conversation_id)
      .maybeSingle();
    if (conversationError) throw conversationError;
    if (
      conversation?.device_id === deviceId &&
      canonicalPhone(conversation.contact_number ?? "") === contactNumber
    ) {
      return { status: "already_processed" };
    }
  }

  const response = await fetchWithTimeout(
    webhook.url,
    {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify(candidate.payload),
    },
    15_000,
  );
  if (!response.ok) throw new Error(`Recovered webhook returned ${response.status}`);
  return { status: "recovered", provider_status: response.status };
}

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
    const { empresaId } = await requireDeviceEmpresaAccess(req, device_id);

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
    const activeDevice = { ...device, ...credentials };
    const expectedUrl = `${Deno.env.get("SUPABASE_URL")}/functions/v1/${device.provider === "uazapi" ? "uazapi-webhook" : "evolution-webhook"}`;
    if (device.provider === "uazapi") {
      let inspection = await inspectUazapiWebhook(supabase, activeDevice, device.id, expectedUrl);
      if (!inspection.valid) {
        await configureAuthenticatedWebhook(supabase, activeDevice, expectedUrl, {
          forceRotation: true,
        });
        inspection = await inspectUazapiWebhook(supabase, activeDevice, device.id, expectedUrl);
      }

      let rawFailures: UazapiWebhookError[] = [];
      let recentErrors: UazapiWebhookError[] = [];
      try {
        const rawErrors = await readUazapiJson(activeDevice, "/webhook/errors");
        rawFailures = Array.isArray(rawErrors) ? (rawErrors as UazapiWebhookError[]) : [];
        recentErrors = rawFailures.slice(0, 5).map((entry) => ({
          created: entry.created,
          event: entry.event,
          status_code: entry.status_code,
          attempts: entry.attempts,
          error: String(entry.error ?? "").slice(0, 240),
          payload_shape: payloadShape(entry.payload),
        }));
      } catch (error) {
        logEvent("uazapi_webhook_error_history_unavailable", {
          error_type: error instanceof Error ? error.name : typeof error,
        });
      }

      const recovery = inspection.valid
        ? await recoverLatestInboundFailure(supabase, device.id, inspection.webhook, rawFailures)
        : { status: "none" as const };

      const { error: auditError } = await supabase.from("channel_audit_logs").insert({
        empresa_id: empresaId,
        action: "uazapi_webhook_diagnostic",
        subject_type: "device",
        subject_id: device.id,
        metadata: {
          provider: "uazapi",
          is_correct: inspection.valid,
          events: inspection.webhook?.events ?? [],
          recent_errors: recentErrors,
          recovery,
        },
      });
      if (auditError) {
        logEvent("uazapi_webhook_diagnostic_audit_failed", {
          error_type: "database_error",
        });
      }

      return new Response(
        JSON.stringify({
          current_url: inspection.valid ? expectedUrl : null,
          expected_url: expectedUrl,
          is_correct: inspection.valid,
          events: inspection.webhook?.events ?? [],
          recent_errors: recentErrors,
          recovery,
        }),
        { headers: { ...corsHeaders, "Content-Type": "application/json" } },
      );
    }

    let rawUrl = String(activeDevice.api_url).replace(/\/+$/, "");
    if (!/^https?:\/\//i.test(rawUrl)) rawUrl = `https://${rawUrl}`;

    const res = await fetchWithTimeout(
      `${rawUrl}/webhook/find/${device.instance_name}`,
      {
        headers: { apikey: activeDevice.api_token ?? "" },
      },
      15_000,
    );

    const webhookData = res.ok ? await res.json() : null;
    const currentUrl = webhookData?.url || webhookData?.webhook?.url || null;
    const isCorrect = currentUrl === expectedUrl;

    if (!isCorrect) {
      await configureAuthenticatedWebhook(supabase, activeDevice, expectedUrl, {
        forceRotation: true,
      });
    } else {
      await configureAuthenticatedWebhook(supabase, activeDevice, expectedUrl);
    }

    return new Response(
      JSON.stringify({
        current_url: currentUrl,
        expected_url: expectedUrl,
        is_correct: true,
      }),
      {
        headers: { ...corsHeaders, "Content-Type": "application/json" },
      },
    );
  } catch (error) {
    logEvent("check_webhook_failed", {
      error_type: error instanceof Error ? error.name : typeof error,
    });
    return new Response(JSON.stringify({ error: "Não foi possível verificar o webhook." }), {
      status: 500,
      headers: { ...corsHeaders, "Content-Type": "application/json" },
    });
  }
});
