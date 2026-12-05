export const VOICE_TRANSCRIPTION_FLAG = "eva.voice_transcription";
export const VOICE_TRANSCRIPTION_PROVIDER = "fake" as const;
export const DEFAULT_VOICE_TRANSCRIPTION_MAX_BYTES = 20 * 1024 * 1024;
export const SUPPORTED_VOICE_MIME_TYPES = new Set([
  "audio/ogg",
  "audio/opus",
  "audio/mpeg",
  "audio/mp4",
  "audio/wav",
  "audio/webm",
]);

export type VoiceTranscriptionStatus = "pending" | "succeeded" | "failed" | "skipped";

export type VoiceTranscriptionRequest = {
  idempotencyKey: string;
  mimeType?: string | null;
  byteLength?: number | null;
  enabled?: boolean;
};

export type VoiceTranscriptionResult = {
  provider: typeof VOICE_TRANSCRIPTION_PROVIDER;
  status: VoiceTranscriptionStatus;
  reason: string | null;
  transcript: string | null;
  idempotencyKey: string;
};

function normalizedMimeType(value: string | null | undefined) {
  return String(value ?? "")
    .split(";", 1)[0]
    .trim()
    .toLowerCase();
}

function deterministicFakeTranscript(idempotencyKey: string) {
  // Preserve deterministic behavior without displaying an inbound identifier.
  void idempotencyKey;
  return "[Transcrição de teste disponível]";
}

/**
 * This contract intentionally never receives audio bytes or a URL. The only
 * provider available here is deterministic and local. It is not wired into
 * the existing inbound pipeline until a separate, approved tenant rollout.
 */
export function transcribeInboundVoice(
  request: VoiceTranscriptionRequest,
): VoiceTranscriptionResult {
  const idempotencyKey = request.idempotencyKey.trim();
  if (!idempotencyKey) {
    return {
      provider: VOICE_TRANSCRIPTION_PROVIDER,
      status: "failed",
      reason: "missing_idempotency_key",
      transcript: null,
      idempotencyKey: "",
    };
  }

  if (!request.enabled) {
    return {
      provider: VOICE_TRANSCRIPTION_PROVIDER,
      status: "skipped",
      reason: "tenant_disabled",
      transcript: null,
      idempotencyKey,
    };
  }

  const mimeType = normalizedMimeType(request.mimeType);
  if (!SUPPORTED_VOICE_MIME_TYPES.has(mimeType)) {
    return {
      provider: VOICE_TRANSCRIPTION_PROVIDER,
      status: "failed",
      reason: "unsupported_mime_type",
      transcript: null,
      idempotencyKey,
    };
  }

  if (
    typeof request.byteLength === "number" &&
    (!Number.isSafeInteger(request.byteLength) ||
      request.byteLength < 0 ||
      request.byteLength > DEFAULT_VOICE_TRANSCRIPTION_MAX_BYTES)
  ) {
    return {
      provider: VOICE_TRANSCRIPTION_PROVIDER,
      status: "failed",
      reason: "media_too_large",
      transcript: null,
      idempotencyKey,
    };
  }

  return {
    provider: VOICE_TRANSCRIPTION_PROVIDER,
    status: "succeeded",
    reason: "fake_deterministic",
    transcript: deterministicFakeTranscript(idempotencyKey),
    idempotencyKey,
  };
}

export function voiceTranscriptInboxContent(result: VoiceTranscriptionResult) {
  if (result.status === "succeeded" && result.transcript) return result.transcript;
  if (result.status === "skipped") return "[Áudio recebido — transcrição desativada]";
  return "[Áudio recebido — transcrição indisponível]";
}
