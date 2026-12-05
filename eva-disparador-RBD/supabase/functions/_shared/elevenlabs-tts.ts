export const ELEVENLABS_TTS_MODEL = "eleven_flash_v2_5";
/** Eleven v4: multilíngue (inclui português), escolhido pelo dono em 28/10. */
export const ELEVENLABS_TTS_MODEL_V4 = "eleven_v4";
export const ELEVENLABS_TTS_MODELS: readonly string[] = [
  ELEVENLABS_TTS_MODEL,
  ELEVENLABS_TTS_MODEL_V4,
];
export const ELEVENLABS_TTS_OUTPUT_FORMAT = "opus_48000_64";
export const ELEVENLABS_TTS_URL_PREFIX = "https://api.elevenlabs.io/v1/text-to-speech";
export const DEFAULT_ELEVENLABS_TTS_TIMEOUT_MS = 15_000;
export const MAX_ELEVENLABS_TTS_TIMEOUT_MS = 30_000;
export const MAX_ELEVENLABS_TTS_BYTES = 2 * 1024 * 1024;

export type ElevenLabsSpeechRequest = {
  idempotencyKey: string;
  text: string;
  voiceId: string;
  networkAllowed: boolean;
  evaPlatformApiKey?: string | null;
  modelId?: string;
  outputFormat?: string;
  maxTextChars?: number;
  zeroRetention?: boolean;
  timeoutMs?: number;
};

export type ElevenLabsSpeechResult =
  | { status: "skipped"; reason: "provider_network_disabled" | "provider_not_configured" }
  | {
      status: "failed";
      reason:
        | "missing_idempotency_key"
        | "invalid_voice_id"
        | "empty_text"
        | "text_too_large"
        | "unsupported_model"
        | "unsupported_output_format"
        | "provider_timeout"
        | "provider_unavailable"
        | "provider_rejected"
        | "empty_audio"
        | "audio_too_large";
    }
  | {
      status: "succeeded";
      audioDataUrl: string;
      byteLength: number;
      mimeType: "audio/ogg";
      modelId: string;
      outputFormat: string;
    };

type FetchLike = (input: RequestInfo | URL, init?: RequestInit) => Promise<Response>;

function boundedTimeoutMs(value: number | undefined): number {
  if (!Number.isFinite(value) || (value ?? 0) <= 0) return DEFAULT_ELEVENLABS_TTS_TIMEOUT_MS;
  return Math.min(Math.floor(value as number), MAX_ELEVENLABS_TTS_TIMEOUT_MS);
}

function bytesToBase64(bytes: Uint8Array): string {
  let binary = "";
  const chunkSize = 0x8000;
  for (let offset = 0; offset < bytes.length; offset += chunkSize) {
    binary += String.fromCharCode(...bytes.subarray(offset, offset + chunkSize));
  }
  return btoa(binary);
}

/**
 * Server-side-only ElevenLabs speech renderer. It receives EVA's already
 * approved response text and returns one ephemeral data URL for the governed
 * WhatsApp dispatcher. No audio, base64, provider body or credential is logged
 * or persisted by this adapter.
 */
export async function generateSpeechWithElevenLabs(
  request: ElevenLabsSpeechRequest,
  fetchImpl: FetchLike = fetch,
): Promise<ElevenLabsSpeechResult> {
  if (!request.idempotencyKey.trim()) {
    return { status: "failed", reason: "missing_idempotency_key" };
  }
  const text = request.text.trim();
  if (!text) return { status: "failed", reason: "empty_text" };
  const maxTextChars = Math.max(80, Math.min(1200, request.maxTextChars ?? 600));
  if (text.length > maxTextChars) return { status: "failed", reason: "text_too_large" };

  const voiceId = request.voiceId.trim();
  if (!/^[A-Za-z0-9_-]{8,80}$/.test(voiceId)) {
    return { status: "failed", reason: "invalid_voice_id" };
  }
  const modelId = request.modelId?.trim() || ELEVENLABS_TTS_MODEL;
  if (!ELEVENLABS_TTS_MODELS.includes(modelId)) {
    return { status: "failed", reason: "unsupported_model" };
  }
  const outputFormat = request.outputFormat?.trim() || ELEVENLABS_TTS_OUTPUT_FORMAT;
  if (!["opus_48000_32", "opus_48000_64"].includes(outputFormat)) {
    return { status: "failed", reason: "unsupported_output_format" };
  }
  if (!request.networkAllowed) {
    return { status: "skipped", reason: "provider_network_disabled" };
  }
  const apiKey = request.evaPlatformApiKey?.trim();
  if (!apiKey) return { status: "skipped", reason: "provider_not_configured" };

  const url = new URL(`${ELEVENLABS_TTS_URL_PREFIX}/${encodeURIComponent(voiceId)}`);
  url.searchParams.set("output_format", outputFormat);
  if (request.zeroRetention === true) url.searchParams.set("enable_logging", "false");

  const controller = new AbortController();
  let timedOut = false;
  const timeout = setTimeout(() => {
    timedOut = true;
    controller.abort();
  }, boundedTimeoutMs(request.timeoutMs));

  let response: Response;
  try {
    response = await fetchImpl(url, {
      method: "POST",
      headers: {
        "Content-Type": "application/json",
        "xi-api-key": apiKey,
      },
      body: JSON.stringify({ text, model_id: modelId }),
      signal: controller.signal,
    });
  } catch {
    return { status: "failed", reason: timedOut ? "provider_timeout" : "provider_unavailable" };
  } finally {
    clearTimeout(timeout);
  }
  if (!response.ok) return { status: "failed", reason: "provider_rejected" };

  let bytes: Uint8Array;
  try {
    bytes = new Uint8Array(await response.arrayBuffer());
  } catch {
    return { status: "failed", reason: "provider_rejected" };
  }
  if (bytes.byteLength === 0) return { status: "failed", reason: "empty_audio" };
  if (bytes.byteLength > MAX_ELEVENLABS_TTS_BYTES) {
    bytes.fill(0);
    return { status: "failed", reason: "audio_too_large" };
  }

  const audioDataUrl = `data:audio/ogg;base64,${bytesToBase64(bytes)}`;
  const byteLength = bytes.byteLength;
  bytes.fill(0);
  return {
    status: "succeeded",
    audioDataUrl,
    byteLength,
    mimeType: "audio/ogg",
    modelId,
    outputFormat,
  };
}
