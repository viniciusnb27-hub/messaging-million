import { decodeEvolutionMediaResponse } from "../_shared/evolution-media-response.ts";
import { integrationSpendAllowed } from "../_shared/integration-spend-gate.ts";
import {
  EVA_ELEVENLABS_PLATFORM_SECRET_NAME,
  transcribeWithElevenLabs,
} from "../_shared/elevenlabs-scribe.ts";
import {
  createServiceClient,
  errorResponse,
  getDeviceCredentials,
  handlePreflight,
  HttpError,
  jsonResponse,
  logEvent,
  readValidatedJson,
  requireInternalOrServiceRoleRequest,
  requirePost,
  z,
} from "../_shared/request-security.ts";
import { prepareVoiceTranscriptAgentMessage } from "../_shared/voice-transcription-worker.ts";
import { AUDIO_UNTRANSCRIBED_MARKER } from "../_shared/sales-n2.ts";

const requestSchema = z
  .object({
    limit: z.number().int().min(1).max(25).optional().default(5),
    media_envelopes: z
      .array(
        z
          .object({
            job_id: z.string().uuid(),
            idempotency_key_hash: z.string().regex(/^[0-9a-f]{64}$/),
            expected_media_sha256: z
              .string()
              .regex(/^[0-9a-f]{64}$/)
              .nullable(),
            provider: z.enum(["evolution", "uazapi"]),
            evolution_message: z.record(z.string(), z.unknown()).optional(),
            uazapi_message_id: z.string().min(1).max(512).optional(),
          })
          .strict(),
      )
      .max(25)
      .optional()
      .default([]),
  })
  .strict();

type VoiceJob = {
  id: string;
  empresa_id: string;
  device_id: string;
  idempotency_key_hash: string;
  mime_type: string;
  byte_length: number | string;
  incoming_message_id: string;
  conversation_id: string;
  agent_id: string;
  egress_authorization_id: string;
  claim_token: string;
  provider: "uazapi" | null;
  provider_message_reference: string | null;
};

type MediaEnvelope = z.infer<typeof requestSchema>["media_envelopes"][number];
type ServiceClient = ReturnType<typeof createServiceClient>;
type JobOutcome = "succeeded" | "retryable" | "failed" | "skipped";
type EvolutionMediaRuntime = { origin: string; apiToken: string };
type UazapiMediaRuntime = { origin: string; instanceToken: string };

const TRANSCRIPT_PREFIX = "[Áudio transcrito]\n";
const MAX_EVOLUTION_RESPONSE_OVERHEAD_BYTES = 65_536;
const EVOLUTION_TIMEOUT_MS = 15_000;
const UAZAPI_TIMEOUT_MS = 15_000;
const UAZAPI_READ_RECEIPT_TIMEOUT_MS = 5_000;

function durableUazapiEnvelope(job: VoiceJob): MediaEnvelope | undefined {
  if (job.provider !== "uazapi" || !job.provider_message_reference?.trim()) return undefined;
  return {
    job_id: job.id,
    idempotency_key_hash: job.idempotency_key_hash,
    expected_media_sha256: null,
    provider: "uazapi",
    uazapi_message_id: job.provider_message_reference,
  };
}

function exactEnabled(name: string): boolean {
  return Deno.env.get(name)?.trim() === "true";
}

function boundedByteLength(value: number | string): number | null {
  const parsed = typeof value === "number" ? value : Number(value);
  return Number.isSafeInteger(parsed) && parsed > 0 && parsed <= 20 * 1024 * 1024 ? parsed : null;
}

function normalizedHttpsOrigin(value: string | undefined): string | null {
  try {
    const url = new URL(value?.trim() ?? "");
    if (url.protocol !== "https:" || url.username || url.password || url.search || url.hash) {
      return null;
    }
    return url.origin;
  } catch {
    return null;
  }
}

async function readJsonBounded(response: Response, maxBytes: number): Promise<unknown> {
  const contentLength = Number(response.headers.get("content-length") ?? 0);
  if (Number.isFinite(contentLength) && contentLength > maxBytes) {
    throw new HttpError(413, "evolution_media_response_too_large", "Mídia excede o limite.");
  }
  if (!response.body) throw new HttpError(502, "evolution_media_empty", "Mídia indisponível.");

  const reader = response.body.getReader();
  const chunks: Uint8Array[] = [];
  let total = 0;
  try {
    while (true) {
      const { done, value } = await reader.read();
      if (done) break;
      total += value.byteLength;
      if (total > maxBytes) {
        await reader.cancel();
        throw new HttpError(413, "evolution_media_response_too_large", "Mídia excede o limite.");
      }
      chunks.push(value);
    }
  } finally {
    reader.releaseLock();
  }

  const bytes = new Uint8Array(total);
  let offset = 0;
  for (const chunk of chunks) {
    bytes.set(chunk, offset);
    offset += chunk.byteLength;
  }
  try {
    return JSON.parse(new TextDecoder().decode(bytes));
  } catch {
    throw new HttpError(502, "evolution_media_invalid_response", "Mídia indisponível.");
  } finally {
    bytes.fill(0);
    for (const chunk of chunks) chunk.fill(0);
  }
}

async function resolveEvolutionMediaRuntime(
  service: ServiceClient,
  job: VoiceJob,
): Promise<EvolutionMediaRuntime> {
  if (
    !exactEnabled("EVA_VOICE_EVOLUTION_MEDIA_FETCH_ENABLED") ||
    Deno.env.get("EVA_VOICE_EVOLUTION_API_VERSION")?.trim() !== "v2"
  ) {
    throw new HttpError(423, "evolution_media_fetch_disabled", "Aquisição de mídia desabilitada.");
  }

  const configuredOrigin = normalizedHttpsOrigin(Deno.env.get("EVOLUTION_URL"));
  if (!configuredOrigin) {
    throw new HttpError(503, "evolution_media_config_invalid", "Evolution não configurada.");
  }
  const credentials = await getDeviceCredentials(service, job.device_id);
  const credentialOrigin = normalizedHttpsOrigin(credentials.api_url ?? undefined);
  if (credentialOrigin !== configuredOrigin || !credentials.api_token?.trim()) {
    throw new HttpError(503, "evolution_media_config_mismatch", "Evolution não configurada.");
  }
  return { origin: configuredOrigin, apiToken: credentials.api_token.trim() };
}

async function fetchEvolutionMedia(
  runtime: EvolutionMediaRuntime,
  job: VoiceJob,
  instanceName: string,
  evolutionMessage: Record<string, unknown>,
): Promise<unknown> {
  const controller = new AbortController();
  const timeout = setTimeout(() => controller.abort(), EVOLUTION_TIMEOUT_MS);
  let response: Response;
  try {
    response = await fetch(
      `${runtime.origin}/chat/getBase64FromMediaMessage/${encodeURIComponent(instanceName)}`,
      {
        method: "POST",
        headers: {
          apikey: runtime.apiToken,
          "content-type": "application/json",
        },
        body: JSON.stringify({ message: evolutionMessage, convertToMp4: false }),
        signal: controller.signal,
      },
    );
  } catch {
    throw new HttpError(502, "evolution_media_unavailable", "Mídia indisponível.");
  } finally {
    clearTimeout(timeout);
  }
  if (!response.ok) {
    throw new HttpError(502, "evolution_media_rejected", "Mídia indisponível.");
  }

  const expectedBytes = boundedByteLength(job.byte_length);
  if (!expectedBytes) {
    throw new HttpError(422, "invalid_declared_media_size", "Mídia inválida.");
  }
  return readJsonBounded(
    response,
    Math.ceil(expectedBytes / 3) * 4 + MAX_EVOLUTION_RESPONSE_OVERHEAD_BYTES,
  );
}

async function resolveUazapiMediaRuntime(
  service: ServiceClient,
  job: VoiceJob,
): Promise<UazapiMediaRuntime> {
  if (
    !exactEnabled("EVA_VOICE_UAZAPI_MEDIA_FETCH_ENABLED") ||
    Deno.env.get("EVA_VOICE_UAZAPI_API_VERSION")?.trim() !== "v2"
  ) {
    throw new HttpError(423, "uazapi_media_fetch_disabled", "Aquisição de mídia desabilitada.");
  }
  const configuredOrigin = normalizedHttpsOrigin(Deno.env.get("UAZAPI_URL"));
  if (!configuredOrigin) {
    throw new HttpError(503, "uazapi_media_config_invalid", "UAZAPI não configurada.");
  }
  const credentials = await getDeviceCredentials(service, job.device_id);
  const credentialOrigin = normalizedHttpsOrigin(credentials.api_url ?? undefined);
  if (credentialOrigin !== configuredOrigin || !credentials.instance_token?.trim()) {
    throw new HttpError(503, "uazapi_media_config_mismatch", "UAZAPI não configurada.");
  }
  return { origin: configuredOrigin, instanceToken: credentials.instance_token.trim() };
}

async function fetchUazapiMedia(
  runtime: UazapiMediaRuntime,
  job: VoiceJob,
  messageId: string,
): Promise<unknown> {
  const controller = new AbortController();
  const timeout = setTimeout(() => controller.abort(), UAZAPI_TIMEOUT_MS);
  let response: Response;
  try {
    response = await fetch(`${runtime.origin}/message/download`, {
      method: "POST",
      headers: { token: runtime.instanceToken, "content-type": "application/json" },
      // Never request a provider transcript or a public media link: one central
      // EVA ElevenLabs integration receives only this bounded in-memory audio.
      body: JSON.stringify({
        id: messageId,
        return_base64: true,
        return_link: false,
        transcribe: false,
      }),
      signal: controller.signal,
    });
  } catch {
    throw new HttpError(502, "uazapi_media_unavailable", "Mídia indisponível.");
  } finally {
    clearTimeout(timeout);
  }
  if (!response.ok) throw new HttpError(502, "uazapi_media_rejected", "Mídia indisponível.");
  const expectedBytes = boundedByteLength(job.byte_length);
  if (!expectedBytes) throw new HttpError(422, "invalid_declared_media_size", "Mídia inválida.");
  const responseBody = await readJsonBounded(
    response,
    Math.ceil(expectedBytes / 3) * 4 + MAX_EVOLUTION_RESPONSE_OVERHEAD_BYTES,
  );
  const payload =
    responseBody && typeof responseBody === "object" && !Array.isArray(responseBody)
      ? (responseBody as Record<string, unknown>)
      : null;
  return payload
    ? { base64: payload.base64Data, mimetype: payload.mimetype ?? payload.mimeType }
    : responseBody;
}

async function confirmUazapiInboundRead(
  runtime: UazapiMediaRuntime,
  messageId: string,
): Promise<void> {
  const controller = new AbortController();
  const timeout = setTimeout(() => controller.abort(), UAZAPI_READ_RECEIPT_TIMEOUT_MS);
  try {
    const response = await fetch(`${runtime.origin}/message/markread`, {
      method: "POST",
      headers: { token: runtime.instanceToken, "content-type": "application/json" },
      body: JSON.stringify({ id: [messageId] }),
      signal: controller.signal,
    });
    const payload = await response.json().catch(() => null);
    const record =
      payload && typeof payload === "object" && !Array.isArray(payload)
        ? (payload as Record<string, unknown>)
        : null;
    const results = Array.isArray(record?.results) ? record.results : [];
    const confirmed =
      record?.success === true ||
      (results.length > 0 &&
        results.every(
          (item) =>
            item &&
            typeof item === "object" &&
            !Array.isArray(item) &&
            (item as Record<string, unknown>).status === "success",
        ));
    if (!response.ok || !confirmed) throw new Error("uazapi_read_receipt_rejected");
  } finally {
    clearTimeout(timeout);
  }
}

async function markRetryable(
  service: ServiceClient,
  job: VoiceJob,
  category: string,
): Promise<JobOutcome> {
  const { data, error } = await service.rpc("eva_voice_transcription_service_mark_retryable", {
    p_job_id: job.id,
    p_claim_token: job.claim_token,
    p_error_category: category,
    p_safe_error: category,
  });
  if (error) throw error;
  if (data === "failed") await notifyAudioNotUnderstood(service, job);
  return data === "failed" ? "failed" : "retryable";
}

/**
 * F13: transcrição esgotada ou vazia. Com eva.vendas_audio_seguro ligada, marca a
 * mensagem e aciona a Eva, que responde com texto seguro pedindo para escrever.
 * Flag desligada, conversa pausada ou qualquer erro = comportamento de antes.
 */
async function notifyAudioNotUnderstood(service: ServiceClient, job: VoiceJob): Promise<void> {
  try {
    const { data: ctx } = await service.rpc("eva_llm_economy_context", {
      p_empresa_id: job.empresa_id,
      p_conversation_id: null,
    });
    const flags = (ctx as { flags?: Record<string, unknown> } | null)?.flags;
    if (!flags || typeof flags.audioSeguro !== "object" || flags.audioSeguro === null) return;
    const { data: conversation } = await service
      .from("conversations")
      .select("agent_paused, status")
      .eq("id", job.conversation_id)
      .maybeSingle();
    if (!conversation || conversation.agent_paused === true || conversation.status !== "active")
      return;
    const { data: message } = await service
      .from("messages")
      .select("content")
      .eq("id", job.incoming_message_id)
      .maybeSingle();
    if (typeof message?.content === "string" && message.content.startsWith(TRANSCRIPT_PREFIX))
      return;
    await service
      .from("messages")
      .update({ content: AUDIO_UNTRANSCRIBED_MARKER })
      .eq("id", job.incoming_message_id)
      .eq("conversation_id", job.conversation_id);
    await service.rpc("enqueue_agent_message_job", {
      p_incoming_message_id: job.incoming_message_id,
      p_conversation_id: job.conversation_id,
      p_agent_id: job.agent_id,
      p_device_id: job.device_id,
    });
    logEvent("voice_transcription_audio_safe_reply_queued", { job_id: job.id });
  } catch {
    logEvent("voice_transcription_audio_safe_reply_failed", { job_id: job.id });
  }
}

async function markSkipped(
  service: ServiceClient,
  job: VoiceJob,
  reason: string,
): Promise<"skipped"> {
  const { error } = await service.rpc("eva_voice_transcription_service_mark_skipped", {
    p_job_id: job.id,
    p_claim_token: job.claim_token,
    p_reason: reason,
  });
  if (error) throw error;
  return "skipped";
}

async function markSucceeded(service: ServiceClient, job: VoiceJob): Promise<"succeeded"> {
  const { error } = await service.rpc("eva_voice_transcription_service_mark_succeeded", {
    p_job_id: job.id,
    p_claim_token: job.claim_token,
  });
  if (error) throw error;
  return "succeeded";
}

function enqueueAgentMessageJob(
  service: ServiceClient,
  input: {
    p_incoming_message_id: string;
    p_conversation_id: string;
    p_agent_id: string;
    p_device_id: string;
  },
) {
  return service.rpc("enqueue_agent_message_job", input);
}

async function enqueuePreparedTranscript(
  service: ServiceClient,
  job: VoiceJob,
  transcript: string,
): Promise<JobOutcome> {
  const prepared = prepareVoiceTranscriptAgentMessage({
    voiceJobId: job.id,
    incomingMessageId: job.incoming_message_id,
    conversationId: job.conversation_id,
    agentId: job.agent_id,
    deviceId: job.device_id,
    transcript,
    transcriptionStatus: "succeeded",
    // Provider egress has already ended and its one scoped authorization was
    // consumed. The handoff itself has no network or external-effect authority.
    providerNetworkAllowed: false,
    externalEffectsEnabled: false,
    humanTakeoverActive: false,
  });
  if (prepared.outcome !== "enqueue_agent_message") {
    if (prepared.reason === "missing_transcript") await notifyAudioNotUnderstood(service, job);
    return markSkipped(service, job, prepared.reason);
  }

  const { error: messageError } = await service
    .from("messages")
    .update({ content: prepared.content })
    .eq("id", prepared.agentMessageJob.incomingMessageId)
    .eq("conversation_id", prepared.agentMessageJob.conversationId);
  if (messageError) return markRetryable(service, job, "canonical_message_update_failed");

  // Re-read human authority after provider latency and immediately before the
  // durable AI handoff. Request input and an earlier conversation snapshot are
  // never sufficient to authorize this transition.
  const { data: liveConversation, error: liveConversationError } = await service
    .from("conversations")
    .select("id, empresa_id, agent_id, device_id, status, agent_paused")
    .eq("id", job.conversation_id)
    .maybeSingle();
  if (liveConversationError || !liveConversation) {
    return markRetryable(service, job, "human_takeover_recheck_failed");
  }
  if (liveConversation.agent_paused === true || liveConversation.status !== "active") {
    return markSkipped(service, job, "human_takeover_active");
  }
  if (
    liveConversation.empresa_id !== job.empresa_id ||
    liveConversation.agent_id !== job.agent_id ||
    liveConversation.device_id !== job.device_id
  ) {
    return markSkipped(service, job, "voice_context_scope_mismatch");
  }

  const { data: agentMessageJobId, error: enqueueError } = await enqueueAgentMessageJob(service, {
    p_incoming_message_id: prepared.agentMessageJob.incomingMessageId,
    p_conversation_id: prepared.agentMessageJob.conversationId,
    p_agent_id: prepared.agentMessageJob.agentId,
    p_device_id: job.device_id,
  });
  if (enqueueError || !agentMessageJobId) {
    return markRetryable(service, job, "agent_message_enqueue_failed");
  }
  return markSucceeded(service, job);
}

async function processJob(
  service: ServiceClient,
  job: VoiceJob,
  envelope: MediaEnvelope | undefined,
): Promise<JobOutcome> {
  const resolvedEnvelope = envelope ?? durableUazapiEnvelope(job);
  const [
    { data: conversation, error: conversationError },
    { data: message, error: messageError },
    { data: device, error: deviceError },
  ] = await Promise.all([
    service
      .from("conversations")
      .select("id, empresa_id, agent_id, device_id, instance_name, status, agent_paused")
      .eq("id", job.conversation_id)
      .maybeSingle(),
    service
      .from("messages")
      .select("id, conversation_id, content")
      .eq("id", job.incoming_message_id)
      .maybeSingle(),
    service.from("devices").select("id, provider").eq("id", job.device_id).maybeSingle(),
  ]);
  if (conversationError || messageError || deviceError || !conversation || !message || !device) {
    return markRetryable(service, job, "voice_context_unavailable");
  }
  if (conversation.agent_paused === true || conversation.status !== "active") {
    return markSkipped(service, job, "human_takeover_active");
  }
  if (
    conversation.empresa_id !== job.empresa_id ||
    conversation.agent_id !== job.agent_id ||
    conversation.device_id !== job.device_id ||
    message.conversation_id !== job.conversation_id
  ) {
    return markSkipped(service, job, "voice_context_scope_mismatch");
  }
  if (device.provider !== resolvedEnvelope?.provider) {
    return markSkipped(service, job, "voice_provider_scope_mismatch");
  }

  const existingContent = typeof message.content === "string" ? message.content : "";
  if (existingContent.startsWith(TRANSCRIPT_PREFIX)) {
    return enqueuePreparedTranscript(service, job, existingContent.slice(TRANSCRIPT_PREFIX.length));
  }

  if (
    !resolvedEnvelope ||
    resolvedEnvelope.job_id !== job.id ||
    resolvedEnvelope.idempotency_key_hash !== job.idempotency_key_hash ||
    (resolvedEnvelope.provider === "evolution" && !resolvedEnvelope.evolution_message) ||
    (resolvedEnvelope.provider === "uazapi" && !resolvedEnvelope.uazapi_message_id)
  ) {
    return markRetryable(service, job, "private_media_envelope_missing");
  }

  let decodedBytes: Uint8Array | null = null;
  let uazapiRuntime: UazapiMediaRuntime | null = null;
  try {
    let mediaResponse: unknown;
    if (resolvedEnvelope.provider === "evolution") {
      const evolutionRuntime = await resolveEvolutionMediaRuntime(service, job);
      const instanceName =
        typeof conversation.instance_name === "string" ? conversation.instance_name.trim() : "";
      if (!instanceName) return markRetryable(service, job, "evolution_instance_missing");
      mediaResponse = await fetchEvolutionMedia(
        evolutionRuntime,
        job,
        instanceName,
        resolvedEnvelope.evolution_message!,
      );
    } else {
      uazapiRuntime = await resolveUazapiMediaRuntime(service, job);
      mediaResponse = await fetchUazapiMedia(
        uazapiRuntime,
        job,
        resolvedEnvelope.uazapi_message_id!,
      );
    }
    const decoded = await decodeEvolutionMediaResponse(mediaResponse, {
      declaredMimeType: job.mime_type,
      maxBytes: boundedByteLength(job.byte_length) ?? undefined,
      expectedSha256: resolvedEnvelope.expected_media_sha256,
      allowSupportedAudioMimeCorrection: resolvedEnvelope.provider === "uazapi",
    });
    if (decoded.status !== "accepted") {
      return markRetryable(service, job, `evolution_media_${decoded.reason}`);
    }
    decodedBytes = decoded.bytes;

    // Limite de gasto (F14): ElevenLabs pausada = tenta de novo depois, sem gastar.
    if (!(await integrationSpendAllowed(service, job.empresa_id, "elevenlabs"))) {
      return markRetryable(service, job, "spend_limit_paused");
    }
    const providerAudio = Uint8Array.from(decoded.bytes);
    const transcription = await transcribeWithElevenLabs({
      idempotencyKey: job.idempotency_key_hash,
      audio: new Blob([providerAudio.buffer], { type: decoded.mimeType }),
      mimeType: decoded.mimeType,
      networkAllowed: true,
      // ElevenLabs is one EVA platform integration. empresa/device scope above
      // isolates the message; it does not select a franchise-owned credential.
      evaPlatformApiKey: Deno.env.get(EVA_ELEVENLABS_PLATFORM_SECRET_NAME),
      modelId: "scribe_v2",
    });
    providerAudio.fill(0);
    if (transcription.status === "skipped") {
      return markRetryable(service, job, transcription.reason);
    }
    if (transcription.status === "failed") {
      return markRetryable(service, job, transcription.reason);
    }
    // Do not spend the one canary authorization on a failed acquisition or
    // provider attempt. The durable UAZAPI reference lets only this governed
    // job retry; consumption is the final gate after successful transcription.
    const { data: egressConsumed, error: egressError } = await service.rpc(
      "eva_voice_transcription_service_egress_consume",
      {
        p_authorization_id: job.egress_authorization_id,
        p_empresa_id: job.empresa_id,
        p_device_id: job.device_id,
        p_idempotency_key_hash: job.idempotency_key_hash,
      },
    );
    if (egressError || (egressConsumed !== true && egressConsumed !== "true")) {
      return markSkipped(service, job, "transcription_egress_not_authorized");
    }
    if (uazapiRuntime && resolvedEnvelope.provider === "uazapi") {
      try {
        await confirmUazapiInboundRead(uazapiRuntime, resolvedEnvelope.uazapi_message_id!);
        logEvent("voice_transcription_uazapi_read_confirmed", { job_id: job.id });
      } catch {
        // A receipt-sync failure must never discard a successfully understood
        // customer message or trigger a second transcription/provider attempt.
        logEvent("voice_transcription_uazapi_read_confirmation_failed", { job_id: job.id });
      }
    }
    return enqueuePreparedTranscript(service, job, transcription.transcript);
  } catch (error) {
    const category =
      error instanceof HttpError && /^[a-z][a-z0-9_]{0,63}$/.test(error.code)
        ? error.code
        : `${resolvedEnvelope.provider}_media_config_invalid`;
    return markRetryable(service, job, category);
  } finally {
    decodedBytes?.fill(0);
  }
}

Deno.serve(async (request) => {
  const preflight = handlePreflight(request);
  if (preflight) return preflight;

  try {
    requirePost(request);
    await requireInternalOrServiceRoleRequest(request);
    const body = await readValidatedJson(request, requestSchema);
    const service = createServiceClient();
    const workerId = crypto.randomUUID();
    const envelopeByJobId = new Map(body.media_envelopes.map((entry) => [entry.job_id, entry]));

    // The service-only public adapter is the only Edge access path to the
    // sealed private job relation; no browser role can invoke it.
    // A scheduler invocation carries no ephemeral provider envelope. It must
    // still be able to drain the bounded durable UAZAPI queue instead of being
    // limited to zero/one job by the webhook-only envelope count.
    const claimLimit = body.media_envelopes.length
      ? Math.min(body.limit, body.media_envelopes.length)
      : body.limit;
    const claimRpc = body.media_envelopes.length
      ? "eva_voice_transcription_service_claim_jobs"
      : "eva_voice_claim_durable_uazapi_jobs";
    const { data: rawJobs, error: claimError } = await service.rpc(claimRpc, {
      p_limit: claimLimit,
      p_worker_id: workerId,
    });
    if (claimError) {
      throw new HttpError(503, "voice_transcription_queue_unavailable", "Fila indisponível.");
    }
    const jobs = (Array.isArray(rawJobs) ? rawJobs : []) as VoiceJob[];
    const counts: Record<JobOutcome, number> = {
      succeeded: 0,
      retryable: 0,
      failed: 0,
      skipped: 0,
    };
    for (const job of jobs) {
      const outcome = await processJob(service, job, envelopeByJobId.get(job.id));
      counts[outcome] += 1;
      logEvent("voice_transcription_worker_job_completed", {
        job_id: job.id,
        outcome,
      });
    }

    return jsonResponse(request, 200, {
      status: jobs.length ? "COMPLETED" : "IDLE",
      claimed: jobs.length,
      ...counts,
    });
  } catch (error) {
    return errorResponse(request, error);
  }
});
