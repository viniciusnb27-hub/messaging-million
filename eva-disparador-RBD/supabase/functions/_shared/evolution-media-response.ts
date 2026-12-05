import {
  DEFAULT_VOICE_TRANSCRIPTION_MAX_BYTES,
  SUPPORTED_VOICE_MIME_TYPES,
} from "./voice-transcription.ts";

export type EvolutionMediaResponseFailureReason =
  | "invalid_response"
  | "missing_base64"
  | "invalid_base64"
  | "unsupported_mime_type"
  | "mime_type_mismatch"
  | "media_too_large"
  | "hash_mismatch";

export type EvolutionMediaResponseResult =
  | {
      status: "accepted";
      bytes: Uint8Array;
      byteLength: number;
      mimeType: string;
      sha256: string;
    }
  | { status: "rejected"; reason: EvolutionMediaResponseFailureReason };

export type DecodeEvolutionMediaResponseOptions = {
  /** MIME supplied by the authenticated inbound webhook envelope. */
  declaredMimeType: string;
  /** Bound raw-media allocation before decoding. */
  maxBytes?: number;
  /** Optional digest from a previously authenticated media receipt. */
  expectedSha256?: string | null;
  /** Authenticated UAZAPI download may refine one supported audio MIME into another. */
  allowSupportedAudioMimeCorrection?: boolean;
};

const BASE64 = /^(?:[A-Za-z0-9+/]{4})*(?:[A-Za-z0-9+/]{2}==|[A-Za-z0-9+/]{3}=)?$/;
const SHA256_HEX = /^[a-f0-9]{64}$/;

function asRecord(value: unknown): Record<string, unknown> | null {
  return value && typeof value === "object" && !Array.isArray(value)
    ? (value as Record<string, unknown>)
    : null;
}

function normalizedMimeType(value: unknown): string {
  return typeof value === "string" ? value.split(";", 1)[0]?.trim().toLowerCase() || "" : "";
}

function decodedByteLength(base64: string): number {
  const padding = base64.endsWith("==") ? 2 : base64.endsWith("=") ? 1 : 0;
  return (base64.length / 4) * 3 - padding;
}

function decodeStrictBase64(base64: string): Uint8Array | null {
  try {
    const decoded = atob(base64);
    const bytes = new Uint8Array(decoded.length);
    for (let index = 0; index < decoded.length; index += 1)
      bytes[index] = decoded.charCodeAt(index);
    return bytes;
  } catch {
    return null;
  }
}

async function sha256Hex(bytes: Uint8Array): Promise<string> {
  // Deno's current DOM types reject a view whose buffer is merely typed as
  // ArrayBufferLike. Copy into a definite ArrayBuffer before handing it to
  // WebCrypto; this also keeps the digest boundary independent of the caller.
  const stableBytes = Uint8Array.from(bytes);
  const digest = await crypto.subtle.digest("SHA-256", stableBytes.buffer);
  stableBytes.fill(0);
  return Array.from(new Uint8Array(digest), (byte) => byte.toString(16).padStart(2, "0")).join("");
}

/**
 * Decodes only the private Evolution `getBase64FromMediaMessage` response.
 * It performs no networking, accepts no media URL, and retains bytes solely
 * in the returned value for the caller's bounded in-memory provider request.
 */
export async function decodeEvolutionMediaResponse(
  response: unknown,
  options: DecodeEvolutionMediaResponseOptions,
): Promise<EvolutionMediaResponseResult> {
  const payload = asRecord(response);
  if (!payload) return { status: "rejected", reason: "invalid_response" };

  const base64 = payload.base64;
  if (typeof base64 !== "string" || !base64) {
    return { status: "rejected", reason: "missing_base64" };
  }
  // No whitespace, data URLs, URL-safe alphabet, or unpadded variants: each
  // would make media identity and byte-bound validation ambiguous.
  if (!BASE64.test(base64)) return { status: "rejected", reason: "invalid_base64" };

  const maxBytes = options.maxBytes ?? DEFAULT_VOICE_TRANSCRIPTION_MAX_BYTES;
  if (!Number.isSafeInteger(maxBytes) || maxBytes < 1) {
    return { status: "rejected", reason: "media_too_large" };
  }
  const encodedByteLength = decodedByteLength(base64);
  if (encodedByteLength > maxBytes) return { status: "rejected", reason: "media_too_large" };

  const declaredMimeType = normalizedMimeType(options.declaredMimeType);
  if (!SUPPORTED_VOICE_MIME_TYPES.has(declaredMimeType)) {
    return { status: "rejected", reason: "unsupported_mime_type" };
  }
  const responseMimeType = normalizedMimeType(payload.mimetype ?? payload.mimeType);
  if (responseMimeType && !SUPPORTED_VOICE_MIME_TYPES.has(responseMimeType)) {
    return { status: "rejected", reason: "unsupported_mime_type" };
  }
  if (
    responseMimeType &&
    responseMimeType !== declaredMimeType &&
    options.allowSupportedAudioMimeCorrection !== true
  ) {
    return { status: "rejected", reason: "mime_type_mismatch" };
  }
  const mimeType =
    options.allowSupportedAudioMimeCorrection === true && responseMimeType
      ? responseMimeType
      : declaredMimeType;

  const bytes = decodeStrictBase64(base64);
  if (!bytes || bytes.byteLength !== encodedByteLength) {
    return { status: "rejected", reason: "invalid_base64" };
  }

  const sha256 = await sha256Hex(bytes);
  const expectedSha256 = options.expectedSha256?.trim().toLowerCase();
  if (expectedSha256 && (!SHA256_HEX.test(expectedSha256) || expectedSha256 !== sha256)) {
    return { status: "rejected", reason: "hash_mismatch" };
  }

  return { status: "accepted", bytes, byteLength: bytes.byteLength, mimeType, sha256 };
}
