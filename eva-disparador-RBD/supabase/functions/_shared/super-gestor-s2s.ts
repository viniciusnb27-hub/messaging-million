import { hmacSha256Hex } from "./hash.ts";

export const S2S_PATH = "/functions/v1/eva-public-data";
export const S2S_TIMESTAMP_TOLERANCE_SECONDS = 300;
export const S2S_BODY_LIMIT_BYTES = 16 * 1024;

export class S2SRequestError extends Error {
  constructor(
    public readonly status: number,
    public readonly code: string,
    message: string,
  ) {
    super(message);
    this.name = "S2SRequestError";
  }
}

export type S2SAuthenticationOptions<T> = {
  getSecret: () => string;
  parseBody: (value: unknown) => T;
  consumeNonce: (nonce: string, signedAt: Date) => Promise<boolean>;
  nowMs?: () => number;
};

function hasS2SHeaders(request: Request): boolean {
  return ["x-yatta-timestamp", "x-yatta-nonce", "x-yatta-signature"].some((name) =>
    request.headers.has(name),
  );
}

async function secureEqual(left: string, right: string): Promise<boolean> {
  const hash = async (value: string) =>
    new Uint8Array(await crypto.subtle.digest("SHA-256", new TextEncoder().encode(value)));
  const [leftHash, rightHash] = await Promise.all([hash(left), hash(right)]);
  let diff = left.length ^ right.length;
  for (let index = 0; index < leftHash.length; index += 1) {
    diff |= leftHash[index] ^ rightHash[index];
  }
  return diff === 0;
}

async function readBodyBounded(request: Request): Promise<Uint8Array> {
  const reader = request.body?.getReader();
  if (!reader) return new Uint8Array();

  const chunks: Uint8Array[] = [];
  let byteLength = 0;
  try {
    while (true) {
      const { value, done } = await reader.read();
      if (done) break;
      if (!value) continue;
      byteLength += value.byteLength;
      if (byteLength > S2S_BODY_LIMIT_BYTES) {
        try {
          await reader.cancel();
        } catch {
          // The bounded read has already failed closed.
        }
        throw new S2SRequestError(413, "payload_too_large", "Corpo excede o limite permitido.");
      }
      chunks.push(value);
    }
  } finally {
    reader.releaseLock();
  }

  const body = new Uint8Array(byteLength);
  let offset = 0;
  for (const chunk of chunks) {
    body.set(chunk, offset);
    offset += chunk.byteLength;
  }
  return body;
}

export async function authenticateS2S<T>(
  request: Request,
  options: S2SAuthenticationOptions<T>,
): Promise<{ body: T } | null> {
  if (!hasS2SHeaders(request)) return null;

  const timestamp = request.headers.get("x-yatta-timestamp")?.trim() ?? "";
  const nonce = request.headers.get("x-yatta-nonce")?.trim() ?? "";
  const signature = request.headers.get("x-yatta-signature")?.trim() ?? "";
  if (
    !/^\d{10}$/.test(timestamp) ||
    !/^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i.test(nonce) ||
    !/^[0-9a-f]{64}$/.test(signature)
  ) {
    throw new S2SRequestError(401, "invalid_signature", "Assinatura da integração inválida.");
  }

  const timestampSeconds = Number(timestamp);
  const nowMs = options.nowMs?.() ?? Date.now();
  if (
    !Number.isSafeInteger(timestampSeconds) ||
    Math.abs(Math.floor(nowMs / 1000) - timestampSeconds) > S2S_TIMESTAMP_TOLERANCE_SECONDS
  ) {
    throw new S2SRequestError(401, "stale_signature", "A solicitação assinada expirou.");
  }
  if (!request.headers.get("content-type")?.toLowerCase().includes("application/json")) {
    throw new S2SRequestError(415, "unsupported_media_type", "Envie uma solicitação JSON.");
  }

  const contentLength = Number(request.headers.get("content-length") ?? 0);
  if (contentLength > S2S_BODY_LIMIT_BYTES) {
    throw new S2SRequestError(413, "payload_too_large", "Corpo excede o limite permitido.");
  }
  let rawBody: string;
  try {
    rawBody = new TextDecoder("utf-8", { fatal: true }).decode(await readBodyBounded(request));
  } catch (error) {
    if (error instanceof S2SRequestError) throw error;
    throw new S2SRequestError(400, "invalid_encoding", "O corpo precisa estar em UTF-8 válido.");
  }

  const secret = options.getSecret().trim();
  if (new TextEncoder().encode(secret).byteLength < 32) {
    throw new S2SRequestError(
      503,
      "s2s_not_configured",
      "A integração segura ainda não está configurada.",
    );
  }
  const canonical = ["POST", S2S_PATH, timestamp, nonce, rawBody].join("\n");
  const expectedSignature = await hmacSha256Hex(secret, canonical);
  if (!(await secureEqual(expectedSignature, signature))) {
    throw new S2SRequestError(401, "invalid_signature", "Assinatura da integração inválida.");
  }

  const nonceAccepted = await options.consumeNonce(nonce, new Date(timestampSeconds * 1000));
  if (!nonceAccepted) {
    throw new S2SRequestError(409, "replayed_request", "Esta solicitação já foi processada.");
  }

  let parsed: unknown;
  try {
    parsed = rawBody ? JSON.parse(rawBody) : {};
  } catch {
    throw new S2SRequestError(400, "invalid_json", "JSON inválido.");
  }

  try {
    return { body: options.parseBody(parsed) };
  } catch (error) {
    if (error instanceof S2SRequestError) throw error;
    throw new S2SRequestError(400, "invalid_payload", "Payload S2S inválido.");
  }
}
