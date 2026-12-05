import { serve } from "https://deno.land/std@0.168.0/http/server.ts";
import { dispatchInboundMessage, enqueueDeferredInboundMessage } from "../_shared/inbound.ts";
import { canonicalPhone } from "../_shared/phone.ts";
import {
  transcribeInboundVoice,
  voiceTranscriptInboxContent,
} from "../_shared/voice-transcription.ts";
import { captureAndLinkVoiceTranscriptionJob } from "../_shared/voice-transcription-capture.ts";
import { createTelemetry } from "../_shared/telemetry.ts";
import {
  createServiceClient,
  errorResponse,
  HttpError,
  logEvent,
  readLimitedText,
  requireProviderWebhookAuthentication,
} from "../_shared/request-security.ts";

const responseHeaders = { "Content-Type": "application/json; charset=utf-8" };

type ServiceQuery = {
  eq(column: string, value: string): ServiceQuery;
  is(column: string, value: null): ServiceQuery;
  maybeSingle(): Promise<{ data: unknown; error: unknown }>;
};

type ServiceClient = {
  from(relation: string): { select(columns: string): ServiceQuery };
  rpc(
    functionName: string,
    parameters: { p_empresa_id: string },
  ): Promise<{ data: unknown; error: unknown }>;
};

type VoiceCaptureScope = {
  empresaId: string;
  fakeEnabled: boolean;
};

function asRecord(value: unknown): Record<string, unknown> {
  return value && typeof value === "object" && !Array.isArray(value)
    ? (value as Record<string, unknown>)
    : {};
}

function featureFlagIsGloballyEnabled(value: unknown): boolean {
  const status = typeof value === "string" ? JSON.parse(value) : value;
  const candidateFlags = asRecord(status).flags;
  const flags: unknown[] = Array.isArray(candidateFlags) ? candidateFlags : [];
  const voice = flags.map(asRecord).find((flag) => flag.flagKey === "eva.voice_transcription");
  const config = asRecord(voice?.config);
  const hasActorScope = [
    "allowed_user_ids",
    "allowed_position_keys",
    "allowed_business_unit_ids",
  ].some((key) => Array.isArray(config[key]) && config[key].length > 0);
  return voice?.enabled === true && !hasActorScope;
}

/** Audio is EVA-native, while live provider processing remains company opt-in. */
async function resolveVoiceCaptureScope(
  supabase: ServiceClient,
  deviceId: string,
): Promise<VoiceCaptureScope | null> {
  try {
    const { data: assignment, error: assignmentError } = await supabase
      .from("device_empresa_assignments")
      .select("empresa_id")
      .eq("device_id", deviceId)
      .is("released_at", null)
      .maybeSingle();
    const empresaId = asRecord(assignment).empresa_id;
    if (assignmentError || typeof empresaId !== "string") return null;

    const { data: status, error: statusError } = await supabase.rpc(
      "eva_admin_feature_flag_status",
      { p_empresa_id: empresaId },
    );
    return {
      empresaId,
      fakeEnabled: !statusError && featureFlagIsGloballyEnabled(status),
    };
  } catch {
    return null;
  }
}

function boundedAudioByteLength(value: unknown): number | undefined {
  const candidate = typeof value === "string" && /^\d+$/.test(value) ? Number(value) : value;
  return Number.isSafeInteger(candidate) && Number(candidate) > 0 ? Number(candidate) : undefined;
}

async function resolveDeviceEmpresaId(supabase: any, deviceId: string): Promise<string | null> {
  try {
    const { data, error } = await supabase
      .from("device_empresa_assignments")
      .select("empresa_id")
      .eq("device_id", deviceId)
      .is("released_at", null)
      .maybeSingle();
    return !error && typeof data?.empresa_id === "string" ? data.empresa_id : null;
  } catch {
    return null;
  }
}

serve(async (req) => {
  try {
    const supabase = createServiceClient();
    const authenticatedDeviceId = await requireProviderWebhookAuthentication(
      req,
      supabase,
      "evolution",
    );
    const rawBody = await readLimitedText(req);
    const body = JSON.parse(rawBody);
    const event = body.event;
    const msg = body.data;

    const rawInstance = body.instance;
    const instanceName =
      typeof rawInstance === "string" ? rawInstance : rawInstance?.instanceName || "";

    logEvent("evolution_webhook_received", {
      event: String(event ?? "unknown"),
      instance_name: instanceName || "unknown",
    });

    if (event !== "messages.upsert") {
      return new Response(JSON.stringify({ ok: true, event }), {
        headers: responseHeaders,
      });
    }

    const rawJid = msg?.key?.remoteJid || "";
    const fromMe = msg?.key?.fromMe || false;
    const externalMessageId = msg?.key?.id || null;

    if (rawJid.endsWith("@g.us")) {
      logEvent("evolution_webhook_group_ignored");
      return new Response(JSON.stringify({ ok: true, message: "Group message ignored" }), {
        headers: responseHeaders,
      });
    }

    if (fromMe) {
      logEvent("evolution_webhook_outbound_ignored");
      return new Response(JSON.stringify({ ok: true, message: "Own message ignored" }), {
        headers: responseHeaders,
      });
    }

    if (!instanceName) {
      throw new HttpError(400, "missing_instance", "Instância não informada.");
    }

    const { data: device } = await supabase
      .from("devices")
      .select("id, provider, instance_name, status")
      .eq("id", authenticatedDeviceId)
      .eq("provider", "evolution")
      .maybeSingle();

    if (!device || device.instance_name !== instanceName) {
      throw new HttpError(401, "webhook_device_mismatch", "Webhook não autenticado.");
    }

    await supabase
      .from("devices")
      .update({
        status: "connected",
        provider_state: "connected",
        last_health_check_at: new Date().toISOString(),
      })
      .eq("id", device.id);

    const contactNumber = canonicalPhone(rawJid);
    const messageContent =
      msg.message?.conversation ||
      msg.message?.extendedTextMessage?.text ||
      msg.message?.imageMessage?.caption ||
      "";
    const contactName = msg.pushName || rawJid.split("@")[0] || "Contato";

    let mediaType: string | null = null;
    if (msg.message?.imageMessage) {
      mediaType = "image";
    } else if (msg.message?.audioMessage) {
      mediaType = "audio";
    } else if (msg.message?.documentMessage) {
      mediaType = "document";
    } else if (msg.message?.videoMessage) {
      mediaType = "video";
    }

    const mediaUrl = null;
    const audioMessage = msg.message?.audioMessage;
    const audioMimeType = audioMessage?.mimetype || "audio/ogg";
    const byteLength = boundedAudioByteLength(audioMessage?.fileLength);
    const voiceCaptureScope =
      mediaType === "audio"
        ? await resolveVoiceCaptureScope(supabase as unknown as ServiceClient, device.id)
        : null;
    const content =
      mediaType === "audio" && !messageContent
        ? voiceTranscriptInboxContent(
            transcribeInboundVoice({
              idempotencyKey: externalMessageId ?? `${device.id}:${rawJid}`,
              mimeType: audioMimeType,
              byteLength,
              enabled: voiceCaptureScope?.fakeEnabled === true,
            }),
          )
        : messageContent;

    const telemetry = await createTelemetry({
      supabase,
      empresaId: await resolveDeviceEmpresaId(supabase, device.id),
      component: "channel.whatsapp.evolution",
      correlationId: externalMessageId,
    });
    const inboundSpan = await telemetry.span("inbound.received");
    await inboundSpan.event("inbound.device.authenticated", {
      attributes: { provider: "evolution", media_type: mediaType ?? "text" },
    });

    const result = await dispatchInboundMessage({
      supabase,
      device,
      instanceName,
      contactNumber,
      contactName,
      content,
      externalMessageId,
      mediaUrl,
      mediaType,
      // Audio must not reach the agent queue with a fake placeholder. A
      // separate private worker performs the governed media/transcription
      // phase and, only on success, uses the same durable agent-job path.
      deferAgentMessageEnqueue: mediaType === "audio",
      traceId: telemetry.traceId,
      logSource: "evolution_webhook",
    });

    const deferred = asRecord(result.body);
    await inboundSpan.event("inbound.persisted", {
      attributes: { queued: deferred.queued === true, deferred: deferred.deferred === true },
    });
    await inboundSpan.end({ state: "ok" });

    if (
      mediaType === "audio" &&
      voiceCaptureScope &&
      externalMessageId &&
      byteLength &&
      deferred.deferred === true &&
      typeof deferred.incoming_message_id === "string" &&
      typeof deferred.conversation_id === "string" &&
      typeof deferred.agent_id === "string"
    ) {
      const capture = await captureAndLinkVoiceTranscriptionJob({
        service: supabase,
        provider: "evolution",
        empresaId: voiceCaptureScope.empresaId,
        deviceId: device.id,
        externalMessageId,
        mimeType: audioMimeType,
        byteLength,
        incomingMessageId: deferred.incoming_message_id,
        conversationId: deferred.conversation_id,
        agentId: deferred.agent_id,
        contactNumber,
      });

      if (capture.status === "ready") {
        // The provider message is delivered only in-memory to the private
        // worker. No media locator, raw audio, transcript, or credential is
        // written to a table or returned to Evolution.
        const { error: workerError } = await supabase.functions.invoke(
          "voice-transcription-worker",
          {
            body: {
              limit: 1,
              media_envelopes: [
                {
                  job_id: capture.jobId,
                  idempotency_key_hash: capture.idempotencyKeyHash,
                  expected_media_sha256: capture.expectedMediaSha256,
                  evolution_message: asRecord(msg),
                },
              ],
            },
          },
        );
        logEvent(
          workerError
            ? "evolution_webhook_voice_worker_delivery_failed"
            : "evolution_webhook_voice_worker_delivered",
          { job_id: capture.jobId },
        );
      } else {
        const fallbackJobId = await enqueueDeferredInboundMessage(supabase, deferred);
        logEvent("evolution_webhook_voice_fallback_queued", {
          reason: capture.reason,
          job_id: fallbackJobId,
        });
        logEvent("evolution_webhook_voice_capture_deferred", { reason: capture.reason });
      }
    } else if (mediaType === "audio" && deferred.deferred === true) {
      const fallbackJobId = await enqueueDeferredInboundMessage(supabase, deferred);
      logEvent("evolution_webhook_voice_fallback_queued", {
        reason: "voice_capture_not_eligible",
        job_id: fallbackJobId,
      });
    }

    return new Response(JSON.stringify(result.body), {
      status: result.status ?? 200,
      headers: responseHeaders,
    });
  } catch (error) {
    logEvent("evolution_webhook_rejected", {
      error_type: error instanceof Error ? error.name : typeof error,
    });
    return errorResponse(req, error);
  }
});
