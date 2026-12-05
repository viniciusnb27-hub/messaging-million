import {
  DEFAULT_VOICE_TRANSCRIPTION_MAX_BYTES,
  SUPPORTED_VOICE_MIME_TYPES,
} from "./voice-transcription.ts";

export const ELEVENLABS_SCRIBE_MODEL = "scribe_v2";
export const ELEVENLABS_SPEECH_TO_TEXT_URL = "https://api.elevenlabs.io/v1/speech-to-text";
/** One server-side platform secret owned by EVA; never company/franchise configuration. */
export const EVA_ELEVENLABS_PLATFORM_SECRET_NAME = "ELEVENLABS_API_KEY";
export const DEFAULT_ELEVENLABS_SCRIBE_TIMEOUT_MS = 15_000;
export const MAX_ELEVENLABS_SCRIBE_TIMEOUT_MS = 30_000;
export const MAX_ELEVENLABS_TRANSCRIPT_CHARS = 20_000;

export type ElevenLabsTranscriptionRequest = {
  idempotencyKey: string;
  audio: Blob;
  mimeType: string;
  networkAllowed: boolean;
  /** Resolved only from EVA's server-side platform secret. */
  evaPlatformApiKey?: string | null;
  modelId?: string;
  /** Bounded so an untrusted caller cannot hold a worker indefinitely. */
  timeoutMs?: number;
};

export type ElevenLabsTranscriptionResult =
  | { status: "skipped"; reason: "provider_network_disabled" | "provider_not_configured" }
  | {
      status: "failed";
      reason:
        | "missing_idempotency_key"
        | "unsupported_mime_type"
        | "media_too_large"
        | "empty_media"
        | "transcript_too_large"
        | "provider_timeout"
        | "provider_unavailable"
        | "provider_rejected";
    }
  | { status: "succeeded"; transcript: string; modelId: string };

type FetchLike = (input: RequestInfo | URL, init?: RequestInit) => Promise<Response>;

function normalizedMimeType(value: string) {
  return value.split(";", 1)[0]?.trim().toLowerCase() ?? "";
}

function boundedTimeoutMs(value: number | undefined): number {
  if (!Number.isFinite(value) || (value ?? 0) <= 0) return DEFAULT_ELEVENLABS_SCRIBE_TIMEOUT_MS;
  return Math.min(Math.floor(value as number), MAX_ELEVENLABS_SCRIBE_TIMEOUT_MS);
}

/**
 * Server-side-only ElevenLabs Scribe transport. It intentionally accepts a
 * Blob held only for the duration of the request and returns text only. The
 * credential is owned once by the EVA platform. Companies/franchises never
 * supply, store, or select an ElevenLabs credential. empresa/device/job scope
 * isolates the inbound message and authorizes one use of EVA's integration;
 * false is the default and prevents every provider request before the central
 * key is read.
 */
export async function transcribeWithElevenLabs(
  request: ElevenLabsTranscriptionRequest,
  fetchImpl: FetchLike = fetch,
): Promise<ElevenLabsTranscriptionResult> {
  if (!request.idempotencyKey.trim())
    return { status: "failed", reason: "missing_idempotency_key" };

  const mimeType = normalizedMimeType(request.mimeType);
  if (!SUPPORTED_VOICE_MIME_TYPES.has(mimeType)) {
    return { status: "failed", reason: "unsupported_mime_type" };
  }
  if (request.audio.size <= 0) return { status: "failed", reason: "empty_media" };
  if (request.audio.size > DEFAULT_VOICE_TRANSCRIPTION_MAX_BYTES) {
    return { status: "failed", reason: "media_too_large" };
  }
  if (!request.networkAllowed) return { status: "skipped", reason: "provider_network_disabled" };

  const apiKey = request.evaPlatformApiKey?.trim();
  if (!apiKey) return { status: "skipped", reason: "provider_not_configured" };

  const modelId = request.modelId?.trim() || ELEVENLABS_SCRIBE_MODEL;
  const form = new FormData();
  form.set("model_id", modelId);
  form.set("file", request.audio, `inbound.${mimeType.split("/")[1] || "audio"}`);

  const controller = new AbortController();
  let timedOut = false;
  const timeout = setTimeout(() => {
    timedOut = true;
    controller.abort();
  }, boundedTimeoutMs(request.timeoutMs));

  let response: Response;
  try {
    response = await fetchImpl(ELEVENLABS_SPEECH_TO_TEXT_URL, {
      method: "POST",
      headers: { "xi-api-key": apiKey },
      body: form,
      signal: controller.signal,
    });
  } catch {
    // Do not leak provider response text, credentials, host details, or media
    // identifiers through this boundary. The worker records only this enum.
    return {
      status: "failed",
      reason: timedOut ? "provider_timeout" : "provider_unavailable",
    };
  } finally {
    clearTimeout(timeout);
  }
  if (!response.ok) return { status: "failed", reason: "provider_rejected" };

  let payload: unknown;
  try {
    payload = await response.json();
  } catch {
    return { status: "failed", reason: "provider_rejected" };
  }
  const transcript =
    payload &&
    typeof payload === "object" &&
    typeof (payload as { text?: unknown }).text === "string"
      ? (payload as { text: string }).text.trim()
      : "";
  if (!transcript) return { status: "failed", reason: "provider_rejected" };
  if (transcript.length > MAX_ELEVENLABS_TRANSCRIPT_CHARS)
    return { status: "failed", reason: "transcript_too_large" };
  return { status: "succeeded", transcript, modelId };
}
