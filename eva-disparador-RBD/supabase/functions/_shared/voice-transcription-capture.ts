import { sha256Hex } from "./hash.ts";
import {
  DEFAULT_VOICE_TRANSCRIPTION_MAX_BYTES,
  SUPPORTED_VOICE_MIME_TYPES,
} from "./voice-transcription.ts";

type SupabaseLike = any;

type ArmedAuthorizationRow = {
  authorization_id?: unknown;
  synthetic_audio_sha256?: unknown;
};

export type VoiceTranscriptionCaptureInput = {
  service: SupabaseLike;
  /** Provider identifies the opaque message-id namespace, never the ElevenLabs credential. */
  provider: "evolution" | "uazapi";
  empresaId: string;
  deviceId: string;
  externalMessageId: string;
  mimeType: string;
  byteLength: number;
  incomingMessageId: string;
  conversationId: string;
  agentId: string;
  contactNumber: string;
  /** Opaque UAZAPI message id retained privately only for a bounded retry. */
  providerMessageReference?: string;
};

export type VoiceTranscriptionCaptureResult =
  | {
      status: "ready";
      jobId: string;
      idempotencyKeyHash: string;
      expectedMediaSha256: string | null;
    }
  | {
      status: "skipped";
      reason:
        | "invalid_capture_scope"
        | "authorization_unavailable"
        | "capture_unavailable"
        | "provider_reference_unavailable"
        | "link_unavailable";
    };

const SHA256_HEX = /^[0-9a-f]{64}$/;

function normalizeMimeType(value: string): string | null {
  const normalized = value.trim().toLowerCase().split(";", 1)[0];
  return SUPPORTED_VOICE_MIME_TYPES.has(normalized) ? normalized : null;
}

function firstRecord(value: unknown): ArmedAuthorizationRow | null {
  const candidate = Array.isArray(value) ? value[0] : value;
  return candidate && typeof candidate === "object" && !Array.isArray(candidate)
    ? (candidate as ArmedAuthorizationRow)
    : null;
}

/**
 * Creates only an opaque database receipt and binds it to canonical message
 * references. The provider media message is deliberately absent from this
 * contract: it is delivered separately, in-memory, to the private worker.
 */
export async function captureAndLinkVoiceTranscriptionJob(
  input: VoiceTranscriptionCaptureInput,
): Promise<VoiceTranscriptionCaptureResult> {
  const mimeType = normalizeMimeType(input.mimeType);
  if (
    !["evolution", "uazapi"].includes(input.provider) ||
    !input.empresaId ||
    !input.deviceId ||
    !input.externalMessageId ||
    !input.incomingMessageId ||
    !input.conversationId ||
    !input.agentId ||
    !mimeType ||
    !Number.isSafeInteger(input.byteLength) ||
    input.byteLength <= 0 ||
    input.byteLength > DEFAULT_VOICE_TRANSCRIPTION_MAX_BYTES
  ) {
    return { status: "skipped", reason: "invalid_capture_scope" };
  }

  const idempotencyKeyHash = await sha256Hex(
    `${input.provider}:${input.deviceId}:${input.externalMessageId}`,
  );
  const { data: jobId, error: captureError } = await input.service.rpc(
    "eva_voice_transcription_service_capture_job",
    {
      p_empresa_id: input.empresaId,
      p_device_id: input.deviceId,
      p_idempotency_key_hash: idempotencyKeyHash,
      p_mime_type: mimeType,
      p_byte_length: input.byteLength,
    },
  );
  if (captureError || typeof jobId !== "string") {
    return { status: "skipped", reason: "capture_unavailable" };
  }

  // Evolution needs the full inbound object to acquire media, which must stay
  // ephemeral. UAZAPI can re-fetch by its opaque message identifier, so only
  // that provider gets a durable retry reference—never a URL or media bytes.
  if (input.provider === "uazapi") {
    const providerMessageReference = input.providerMessageReference?.trim();
    if (!providerMessageReference || providerMessageReference.length > 512) {
      return { status: "skipped", reason: "provider_reference_unavailable" };
    }
    const { data: recorded, error: recordError } = await input.service.rpc(
      "eva_voice_transcription_service_record_provider_reference",
      {
        p_job_id: jobId,
        p_provider: "uazapi",
        p_provider_message_reference: providerMessageReference,
      },
    );
    if (recordError || recorded !== true) {
      return { status: "skipped", reason: "provider_reference_unavailable" };
    }
  }

  const contactHash = await sha256Hex(input.contactNumber);
  const { data: rawAuthorization, error: authorizationError } = await input.service.rpc(
    "eva_voice_capture_resolve_conversation",
    {
      p_empresa_id: input.empresaId,
      p_device_id: input.deviceId,
      p_idempotency_key_hash: idempotencyKeyHash,
      p_phone_hash: contactHash,
      p_conversation_id: input.conversationId,
      // Contact JIDs can be LIDs.  The private resolver treats this as a
      // fallback only; a conversation-scoped canary is bound to this opaque
      // EVA conversation ID plus the device/company scope.
    },
  );
  const authorization = firstRecord(rawAuthorization);
  const authorizationId = authorization?.authorization_id;
  const expectedMediaSha256 = authorization?.synthetic_audio_sha256 ?? null;
  if (
    authorizationError ||
    typeof authorizationId !== "string" ||
    (expectedMediaSha256 !== null &&
      (typeof expectedMediaSha256 !== "string" || !SHA256_HEX.test(expectedMediaSha256)))
  ) {
    return { status: "skipped", reason: "authorization_unavailable" };
  }

  const { data: linked, error: linkError } = await input.service.rpc(
    "eva_voice_transcription_service_link_job",
    {
      p_job_id: jobId,
      p_incoming_message_id: input.incomingMessageId,
      p_conversation_id: input.conversationId,
      p_agent_id: input.agentId,
      p_egress_authorization_id: authorizationId,
    },
  );
  if (linkError || linked !== true) {
    return { status: "skipped", reason: "link_unavailable" };
  }

  return {
    status: "ready",
    jobId,
    idempotencyKeyHash,
    expectedMediaSha256,
  };
}
