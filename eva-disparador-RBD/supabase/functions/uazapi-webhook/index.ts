import { decideWarmupInbound } from "../_shared/warmupInbound.ts";
import { serve } from "https://deno.land/std@0.168.0/http/server.ts";
import { createClient, type SupabaseClient } from "https://esm.sh/@supabase/supabase-js@2.49.4";
import { handlePedidosInbound } from "../_shared/pedidos-whatsapp-inbound.ts";
import { buildPedidosAiHook, pedidosAiEnabled } from "../_shared/pedidos-ai-runtime.ts";
import { deliverTextMessage } from "../_shared/messageDelivery.ts";
import { createPedidosReply } from "../_shared/pedidos-whatsapp-reply.ts";
import { dispatchInboundMessage, enqueueDeferredInboundMessage } from "../_shared/inbound.ts";
import { canonicalPhone } from "../_shared/phone.ts";
import { resumeCampaignsAfterDeviceRecovery } from "../_shared/deviceRecovery.ts";
import { captureAndLinkVoiceTranscriptionJob } from "../_shared/voice-transcription-capture.ts";
import {
  extractUazapiReceiptEvents,
  ReceiptBatchTooLargeError,
  recordCampaignReceipts,
} from "../_shared/campaign-receipt.ts";
import { DEFAULT_VOICE_TRANSCRIPTION_MAX_BYTES } from "../_shared/voice-transcription.ts";
import { extractCtwaReferral } from "../_shared/whatsapp-ctwa.ts";
import {
  createServiceClient,
  errorResponse,
  getDeviceCredentials,
  HttpError,
  logEvent,
  readLimitedText,
  requireProviderWebhookAuthentication,
} from "../_shared/request-security.ts";

const responseHeaders = { "Content-Type": "application/json; charset=utf-8" };
type ServiceClient = SupabaseClient<any, "public", any>;

type VoiceCaptureScope = { empresaId: string };

function featureFlagIsGloballyEnabled(value: unknown): boolean {
  const status = typeof value === "string" ? JSON.parse(value) : value;
  const flags = Array.isArray(asRecord(status).flags) ? (asRecord(status).flags as unknown[]) : [];
  const voice = flags.map(asRecord).find((flag) => flag.flagKey === "eva.voice_transcription");
  const config = asRecord(voice?.config);
  return (
    voice?.enabled === true &&
    !["allowed_user_ids", "allowed_position_keys", "allowed_business_unit_ids"].some(
      (key) => Array.isArray(config[key]) && config[key].length > 0,
    )
  );
}

/** Voice understanding is EVA-native; live provider processing remains company opt-in. */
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
    return !statusError && featureFlagIsGloballyEnabled(status) ? { empresaId } : null;
  } catch {
    return null;
  }
}

/** Anúncio clique-para-WhatsApp: grava a origem; a falha nunca quebra o webhook. */
async function recordCtwaOrigin(
  supabase: ServiceClient,
  deviceId: string,
  contactNumber: string,
  msg: unknown,
): Promise<void> {
  const referral = extractCtwaReferral(msg);
  if (!referral) return;
  try {
    const { data, error } = await supabase.rpc("eva_whatsapp_ctwa_touch_record", {
      p_device_id: deviceId,
      p_contact_number: contactNumber,
      p_referral: referral,
    });
    const reply = asRecord(data);
    logEvent("uazapi_webhook_ctwa_detected", {
      recorded: !error && reply.recorded === true,
      code: error ? "rpc_error" : typeof reply.code === "string" ? reply.code : "unknown",
    });
  } catch {
    logEvent("uazapi_webhook_ctwa_detected", { recorded: false, code: "exception" });
  }
}

// MobiPedidos (Trem 1): atrás de EVA_PEDIDOS_WHATSAPP_ENABLED. Cliente com schema pedidos só para
// as RPCs de conexão de loja; sem a flag nada disso roda.
const pedidosWhatsappEnabled = () => Deno.env.get("EVA_PEDIDOS_WHATSAPP_ENABLED") === "true";

function pedidosServiceClient(): ServiceClient {
  return createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!, {
    auth: { persistSession: false, autoRefreshToken: false },
    db: { schema: "pedidos" },
  }) as unknown as ServiceClient;
}

/** Espelha na conexão da loja o estado reportado pelo provedor (só para device de loja). */
async function syncPedidosConnection(
  deviceId: string,
  state: "connected" | "disconnected",
): Promise<void> {
  if (!pedidosWhatsappEnabled()) return;
  try {
    const pedidos = pedidosServiceClient();
    const { data } = await pedidos.rpc("whatsapp_connection_for_device", { p_device_id: deviceId });
    const row = asRecord(Array.isArray(data) ? data[0] : data);
    if (typeof row.restaurant_id !== "string") return;
    await pedidos.rpc("whatsapp_connection_upsert", {
      p_restaurant_id: row.restaurant_id,
      p_device_id: deviceId,
      p_status: state,
    });
  } catch {
    logEvent("uazapi_pedidos_connection_sync_failed", {});
  }
}

function boundedAudioByteLength(value: unknown): number | undefined {
  const candidate = typeof value === "string" && /^\d+$/.test(value) ? Number(value) : value;
  return Number.isSafeInteger(candidate) &&
    Number(candidate) > 0 &&
    Number(candidate) <= DEFAULT_VOICE_TRANSCRIPTION_MAX_BYTES
    ? Number(candidate)
    : undefined;
}

function resolveUazapiAudioByteLength(message: Record<string, unknown>): number | undefined {
  const nestedMessage = asRecord(message.message);
  const candidates = [
    message.fileLength,
    message.file_size,
    message.fileSize,
    message.size,
    asRecord(nestedMessage.audioMessage).fileLength,
    asRecord(nestedMessage.audioMessage).file_size,
    asRecord(nestedMessage.audioMessage).fileSize,
    asRecord(nestedMessage.audioMessage).size,
    asRecord(message.audioMessage).fileLength,
    asRecord(message.audioMessage).file_size,
    asRecord(message.audioMessage).fileSize,
    asRecord(message.audioMessage).size,
    asRecord(message.audio).fileLength,
    asRecord(message.audio).file_size,
    asRecord(message.audio).fileSize,
    asRecord(message.audio).size,
  ];
  const declared = candidates.find(
    (value) => value !== undefined && value !== null && value !== "",
  );
  // Some UAZAPI inbound-audio events omit the size even though the authenticated
  // message-download endpoint will provide the media later. Keep the capture
  // bounded by the platform maximum in that narrow case; an explicit malformed
  // or oversized provider value still fails closed.
  if (declared === undefined) {
    return DEFAULT_VOICE_TRANSCRIPTION_MAX_BYTES;
  }
  return boundedAudioByteLength(declared);
}

function diagnosticErrorMessage(error: unknown): string {
  const raw = error instanceof Error ? error.message : String(error);
  return raw
    .replace(/'(?:[^']|'')*'/g, "'[redacted]'")
    .replace(/\b\d{5,}\b/g, "[redacted]")
    .slice(0, 240);
}

function isMessageUpdateEvent(value: unknown): boolean {
  const event = String(value ?? "")
    .trim()
    .toLowerCase();
  return event.includes("messages_update") || event.includes("messages.update");
}

type ConnectionState = "connected" | "disconnected";

function isConnectionEvent(value: unknown): boolean {
  const event = String(value ?? "")
    .trim()
    .toLowerCase()
    .replace(/[._\s-]+/g, "");
  return event === "connection" || event === "connectionupdate";
}

function asRecord(value: unknown): Record<string, unknown> {
  return value && typeof value === "object" && !Array.isArray(value)
    ? (value as Record<string, unknown>)
    : {};
}

/**
 * UAZAPI audio payloads may include a structured media descriptor in `content`.
 * Only a textual caption belongs in the canonical message content; treating the
 * descriptor as a string reaches opt-out normalization and aborts the whole
 * inbound transaction before the governed voice hand-off can be recorded.
 */
function firstTextContent(...candidates: unknown[]): string {
  for (const candidate of candidates) {
    if (typeof candidate === "string") return candidate;
  }
  return "";
}

/**
 * UAZAPI versions use different field names and status spellings for the same
 * connection lifecycle. Unknown values intentionally do not update EVA: a
 * provider event may improve health only when it is unequivocal.
 */
function connectionStateFromPayload(body: Record<string, unknown>): ConnectionState | null {
  const data = asRecord(body.data);
  const instance = asRecord(body.instance);
  const candidates = [
    body.connectionStatus,
    body.status,
    body.state,
    data.connectionStatus,
    data.status,
    data.state,
    instance.connectionStatus,
    instance.status,
    instance.state,
  ];
  for (const candidate of candidates) {
    const state = String(candidate ?? "")
      .trim()
      .toLowerCase();
    if (["connected", "open", "online"].includes(state)) return "connected";
    if (
      [
        "disconnected",
        "close",
        "closed",
        "offline",
        "logged_out",
        "loggedout",
        "logged-out",
        "logged out",
      ].includes(state)
    ) {
      return "disconnected";
    }
  }
  return null;
}

serve(async (req) => {
  let diagnosticService: ServiceClient | null = null;
  let diagnosticDeviceId: string | null = null;
  let diagnosticStage = "initialize";
  try {
    const supabase = createServiceClient();
    diagnosticService = supabase;
    diagnosticStage = "authenticate_webhook";
    const authenticatedDeviceId = await requireProviderWebhookAuthentication(
      req,
      supabase,
      "uazapi",
    );
    diagnosticDeviceId = authenticatedDeviceId;
    diagnosticStage = "parse_payload";
    const rawBody = await readLimitedText(req);
    let body: Record<string, unknown>;
    try {
      const parsed: unknown = JSON.parse(rawBody);
      if (!parsed || typeof parsed !== "object" || Array.isArray(parsed)) {
        throw new HttpError(400, "invalid_payload", "Webhook payload must be an object.");
      }
      body = parsed as Record<string, unknown>;
    } catch (error) {
      if (error instanceof HttpError) throw error;
      throw new HttpError(400, "invalid_json", "Webhook payload is not valid JSON.");
    }
    // UAZAPI has used all of these spellings across deployed versions. They
    // are normalized below and remain subject to webhook authentication.
    const event = body.event || body.EventType || body.eventType || body.type;
    const rawMessage = body.message || body.messages || body.data || {};
    const messages = Array.isArray(rawMessage) ? rawMessage : [rawMessage];
    const firstMessage = messages[0] || {};
    const rawInstance = body.token || body.instance || body.owner || firstMessage.instance || "";
    const instanceName =
      typeof rawInstance === "string"
        ? rawInstance
        : rawInstance?.name || rawInstance?.instanceName || rawInstance?.token || "";

    // body.token is the instance's API token and body.owner its phone number:
    // log only that an instance was named, never the value.
    logEvent("uazapi_webhook_received", {
      event: String(event ?? "unknown"),
      instance_identified: Boolean(instanceName),
    });

    const normalizedEvent = String(event ?? "").toLowerCase();
    if (isMessageUpdateEvent(normalizedEvent)) {
      diagnosticStage = "reconcile_receipts";
      let receiptEvents;
      try {
        receiptEvents = extractUazapiReceiptEvents(messages);
      } catch (error) {
        if (error instanceof ReceiptBatchTooLargeError) {
          throw new HttpError(
            413,
            "receipt_batch_too_large",
            "Receipt batch exceeds the maximum supported event count.",
          );
        }
        throw error;
      }
      // The durable private record is authoritative. Persist it before the
      // existing outbox projection so early receipts remain reconcilable.
      const summary = await recordCampaignReceipts(supabase, authenticatedDeviceId, receiptEvents);
      let outboxTransitions = 0;
      for (const { providerMessageId, receipt } of receiptEvents) {
        const { data: updatedRows, error } = await supabase
          .from("message_delivery_outbox")
          .update({
            status: receipt.status,
            [receipt.timestampColumn]: new Date().toISOString(),
            updated_at: new Date().toISOString(),
          })
          .eq("device_id", authenticatedDeviceId)
          .eq("provider_message_id", providerMessageId)
          .in("status", receipt.allowedCurrentStatuses)
          .select("id");
        if (error) throw error;
        outboxTransitions += Array.isArray(updatedRows) ? updatedRows.length : 0;
      }
      return new Response(
        JSON.stringify({
          ok: true,
          event,
          receipts_received: summary.received,
          receipts_persisted: summary.persisted,
          receipts_new: summary.newObservations,
          receipts_duplicates: summary.duplicates,
          // These are per-observation/per-transition operational counts, never
          // distinct-message or distinct-contact campaign metrics.
          outbox_transitions: outboxTransitions,
          campaign_contact_observation_matches: summary.campaignContactObservationMatches,
          campaign_attempt_observation_matches: summary.campaignAttemptObservationMatches,
          pending: summary.pending,
        }),
        {
          headers: responseHeaders,
        },
      );
    }

    if (isConnectionEvent(normalizedEvent)) {
      diagnosticStage = "reconcile_connection_health";
      const connectionState = connectionStateFromPayload(body);
      if (!connectionState) {
        logEvent("uazapi_connection_event_ignored", {
          reason: "unknown_connection_state",
        });
        return new Response(JSON.stringify({ ok: true, event, health_updated: false }), {
          headers: responseHeaders,
        });
      }

      const { error } = await supabase.rpc("record_device_health", {
        p_device_id: authenticatedDeviceId,
        p_healthy: connectionState === "connected",
        p_provider_state: connectionState,
        p_error_code: connectionState === "connected" ? null : "disconnected",
        // A disconnection is fail-closed immediately; a subsequent explicit
        // connected event or device diagnostic is required to reopen health.
        p_circuit_seconds: connectionState === "connected" ? 0 : 60,
      });
      if (error) throw error;
      await syncPedidosConnection(authenticatedDeviceId, connectionState);
      logEvent("uazapi_connection_health_recorded", { connection_state: connectionState });
      if (connectionState === "connected") {
        await resumeCampaignsAfterDeviceRecovery(supabase, authenticatedDeviceId);
      }
      return new Response(JSON.stringify({ ok: true, event, health_updated: true }), {
        headers: responseHeaders,
      });
    }

    if (event && !normalizedEvent.includes("message")) {
      return new Response(JSON.stringify({ ok: true, event }), {
        headers: responseHeaders,
      });
    }

    const { data: device } = await supabase
      .from("devices")
      .select("id, provider, instance_name, status")
      .eq("id", authenticatedDeviceId)
      .eq("provider", "uazapi")
      .maybeSingle();

    if (!device) {
      throw new Error("Authenticated webhook device was not found");
    }

    await supabase
      .from("devices")
      .update({
        status: "connected",
        provider_state: "connected",
        last_health_check_at: new Date().toISOString(),
      })
      .eq("id", device.id);
    const results: unknown[] = [];
    for (const msg of messages) {
      diagnosticStage = "normalize_message";
      const rawJid = msg?.chatid || msg?.chatId || msg?.key?.remoteJid || "";
      const fromMe = msg?.fromMe ?? msg?.key?.fromMe ?? false;
      if (rawJid.endsWith("@g.us")) continue;
      if (fromMe) {
        // Saída do chip: só o aquecimento observado usa (flag eva.aquecimento_observado, chip no
        // Automind, número fora do CRM). Nunca vira conversa; erro não derruba o lote.
        diagnosticStage = "warmup_outbound";
        await decideWarmupInbound(supabase, {
          deviceId: device.id,
          phone: canonicalPhone(rawJid),
          direction: "out",
          text: firstTextContent(msg?.text, msg?.body, msg?.content, msg?.caption),
          externalId: msg?.messageid || msg?.id || msg?.key?.id || null,
        });
        continue;
      }

      const externalMessageId = msg?.messageid || msg?.id || msg?.key?.id || null;
      const messageType = String(msg?.messageType || msg?.type || "text").toLowerCase();
      const contactNumber = canonicalPhone(rawJid);
      const contactName =
        msg?.senderName || msg?.pushName || msg?.sender_name || rawJid.split("@")[0] || "Contato";
      const messageContent = firstTextContent(msg?.text, msg?.body, msg?.content, msg?.caption);
      const mediaType = ["image", "audio", "document", "video"].find((type) =>
        messageType.includes(type),
      );
      // Gancho MobiPedidos (Trem 1): device com conexão de loja responde aqui e não entra no fluxo
      // EVA. Device sem conexão de loja (ou flag desligada) segue exatamente como antes.
      if (pedidosWhatsappEnabled()) {
        let sendPedidosReply: ((text: string) => Promise<void>) | null = null;
        const pedidosReply = async (text: string) => {
          // Um criador por mensagem recebida: a ordem das respostas compõe a chave de idempotência.
          sendPedidosReply ??= createPedidosReply({
            deliver: (context, number, content) =>
              deliverTextMessage({ ...context, service: supabase } as never, number, content),
            device: { ...device, ...(await getDeviceCredentials(supabase, device.id)) },
            contactNumber,
            messageId: externalMessageId ? String(externalMessageId) : null,
          });
          await sendPedidosReply(text);
        };
        const pedidosService = pedidosServiceClient();
        // Trem 2: agente de IA atrás de EVA_PEDIDOS_AI_ENABLED (o turno roda em waitUntil).
        const aiHook = pedidosAiEnabled()
          ? buildPedidosAiHook({
              pedidosService: pedidosService as never,
              publicService: supabase as never,
              reply: pedidosReply,
            })
          : undefined;
        const aiAudio =
          mediaType === "audio" && externalMessageId
            ? {
                messageId: String(externalMessageId),
                mimeType: String(msg?.mimetype || msg?.mimeType || "audio/ogg"),
                byteLength: resolveUazapiAudioByteLength(asRecord(msg)),
                seconds: Number(msg?.seconds ?? asRecord(msg?.content).seconds) || undefined,
              }
            : null;
        const pedidos = await handlePedidosInbound(
          {
            enabled: true,
            service: pedidosService as never,
            reply: pedidosReply,
            log: (e) => logEvent("uazapi_pedidos_inbound", e),
            ai: aiHook,
          },
          {
            deviceId: device.id,
            contactNumber,
            text: messageContent,
            contactName,
            messageId: externalMessageId ? String(externalMessageId) : null,
            audio: aiAudio,
          },
        );
        if (pedidos.handled) {
          results.push({ pedidos_whatsapp: pedidos.action });
          continue;
        }
      }
      const isAudio = mediaType === "audio";
      const audioMimeType = String(msg?.mimetype || msg?.mimeType || "audio/ogg");
      const byteLength = resolveUazapiAudioByteLength(asRecord(msg));
      const voiceCaptureScope = isAudio
        ? await resolveVoiceCaptureScope(supabase, device.id)
        : null;
      // Audio locators are deliberately never persisted. The worker resolves
      // only the authenticated UAZAPI message id into a bounded in-memory blob.
      const mediaUrl = isAudio
        ? null
        : mediaType
          ? msg?.file || msg?.mediaUrl || msg?.url || null
          : null;
      diagnosticStage = "dispatch_inbound_message";
      const result = await dispatchInboundMessage({
        supabase,
        device,
        instanceName: device.instance_name,
        contactNumber,
        contactName,
        content: messageContent || (mediaType ? `[${mediaType} recebido]` : ""),
        externalMessageId,
        mediaUrl,
        mediaType: mediaType || null,
        deferAgentMessageEnqueue: isAudio,
        logSource: "uazapi_webhook",
      });
      results.push(result.body);
      await recordCtwaOrigin(supabase, device.id, contactNumber, msg);
      const deferred = asRecord(result.body);
      if (
        isAudio &&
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
          provider: "uazapi",
          empresaId: voiceCaptureScope.empresaId,
          deviceId: device.id,
          externalMessageId,
          mimeType: audioMimeType,
          byteLength,
          incomingMessageId: deferred.incoming_message_id,
          conversationId: deferred.conversation_id,
          agentId: deferred.agent_id,
          contactNumber,
          providerMessageReference: externalMessageId,
        });
        if (capture.status === "ready") {
          // Do not synchronously call one Edge Function from another. The
          // service-only scheduler claims this linked durable receipt, which
          // survives webhook timeouts and contains no media URL/base64.
          logEvent("uazapi_webhook_voice_job_captured", { job_id: capture.jobId });
        } else {
          const fallbackJobId = await enqueueDeferredInboundMessage(supabase, deferred);
          logEvent("uazapi_webhook_voice_fallback_queued", {
            reason: capture.reason,
            job_id: fallbackJobId,
          });
          logEvent("uazapi_webhook_voice_capture_deferred", { reason: capture.reason });
        }
      } else if (isAudio && deferred.deferred === true) {
        const fallbackJobId = await enqueueDeferredInboundMessage(supabase, deferred);
        logEvent("uazapi_webhook_voice_fallback_queued", {
          reason: "voice_capture_not_eligible",
          job_id: fallbackJobId,
        });
      }
    }

    return new Response(JSON.stringify({ ok: true, processed: results.length, results }), {
      headers: responseHeaders,
    });
  } catch (error) {
    if (diagnosticService && diagnosticDeviceId) {
      try {
        const { data: assignment } = await diagnosticService
          .from("device_empresa_assignments")
          .select("empresa_id")
          .eq("device_id", diagnosticDeviceId)
          .is("released_at", null)
          .maybeSingle();
        if (assignment?.empresa_id) {
          await diagnosticService.from("channel_audit_logs").insert({
            empresa_id: assignment.empresa_id,
            action: "uazapi_webhook_failure",
            subject_type: "device",
            subject_id: diagnosticDeviceId,
            metadata: {
              stage: diagnosticStage,
              error_name: error instanceof Error ? error.name : typeof error,
              error_code:
                error && typeof error === "object" && "code" in error
                  ? String((error as { code?: unknown }).code ?? "")
                  : null,
              error: diagnosticErrorMessage(error),
            },
          });
        }
      } catch {
        // The original webhook failure remains authoritative.
      }
    }
    logEvent("uazapi_webhook_rejected", {
      error_type: error instanceof Error ? error.name : typeof error,
    });
    return errorResponse(req, error);
  }
});
