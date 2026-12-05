import { configuredPatientBrowserOrigins } from "./patient-browser-origins.ts";
import { canonicalBrazilianWhatsAppPhone } from "./phone.ts";
import { countFailureInLedger } from "./failure-log.ts";

// v2 adds the 5-year retention wording to the sign-up consent (owner, 26/10). v1 stays
// accepted so a browser still running the previous build can finish its sign-up.
export const SELF_REGISTRATION_CONSENT_VERSION = "portal-patient-registration-v2";
export const SELF_REGISTRATION_CONSENT_VERSIONS: readonly unknown[] = [
  "portal-patient-registration-v1",
  SELF_REGISTRATION_CONSENT_VERSION,
];
const LOCAL_DEV_ORIGINS = new Set(["http://localhost:5173", "http://127.0.0.1:5173"]);

function isSelfRegistrationOrigin(origin: string): boolean {
  return configuredPatientBrowserOrigins().includes(origin) || LOCAL_DEV_ORIGINS.has(origin);
}

const UUID = /^[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}$/i;
const encoder = new TextEncoder();

export function responseHeaders(request: Request): HeadersInit {
  const origin = request.headers.get("origin")?.replace(/\/$/, "") ?? "";
  return {
    ...(isSelfRegistrationOrigin(origin) ? { "Access-Control-Allow-Origin": origin } : {}),
    "Access-Control-Allow-Headers": "authorization, apikey, content-type, x-client-info",
    "Access-Control-Allow-Methods": "POST, OPTIONS",
    "Cache-Control": "no-store",
    "Content-Type": "application/json; charset=utf-8",
    Pragma: "no-cache",
    Vary: "Origin",
  };
}

export function preflight(request: Request): Response | null {
  if (request.method !== "OPTIONS") return null;
  const origin = request.headers.get("origin")?.replace(/\/$/, "") ?? "";
  return new Response(null, {
    status: isSelfRegistrationOrigin(origin) ? 204 : 403,
    headers: responseHeaders(request),
  });
}

export function hasAllowedOrigin(request: Request): boolean {
  const origin = request.headers.get("origin")?.replace(/\/$/, "") ?? "";
  return isSelfRegistrationOrigin(origin);
}

export function json(request: Request, status: number, body: unknown): Response {
  return new Response(JSON.stringify(body), { status, headers: responseHeaders(request) });
}

export function neutral(request: Request): Response {
  return json(request, 202, { accepted: true });
}

export async function readJson(request: Request, maxBytes = 4_096): Promise<unknown> {
  const declaredLength = request.headers.get("content-length");
  if (declaredLength !== null) {
    const parsedLength = Number(declaredLength);
    if (!Number.isSafeInteger(parsedLength) || parsedLength < 0 || parsedLength > maxBytes)
      throw new Error("payload_too_large");
  }
  if (!request.body) throw new Error("invalid_json");

  const reader = request.body.getReader();
  const chunks: Uint8Array[] = [];
  let total = 0;
  try {
    while (true) {
      const { done, value } = await reader.read();
      if (done) break;
      total += value.byteLength;
      if (total > maxBytes) {
        await reader.cancel().catch(() => undefined);
        throw new Error("payload_too_large");
      }
      chunks.push(value);
    }

    const bytes = new Uint8Array(total);
    let offset = 0;
    for (const chunk of chunks) {
      bytes.set(chunk, offset);
      offset += chunk.byteLength;
    }
    try {
      return JSON.parse(new TextDecoder("utf-8", { fatal: true }).decode(bytes)) as unknown;
    } finally {
      bytes.fill(0);
    }
  } finally {
    for (const chunk of chunks) chunk.fill(0);
    reader.releaseLock();
  }
}

export function digits(value: unknown): string {
  return typeof value === "string" ? value.replace(/\D/g, "") : "";
}

export function validCpf(value: string): boolean {
  if (!/^\d{11}$/.test(value) || /^([0-9])\1{10}$/.test(value)) return false;
  const digit = (length: number) => {
    let sum = 0;
    for (let index = 0; index < length; index += 1)
      sum += Number(value[index]) * (length + 1 - index);
    const remainder = (sum * 10) % 11;
    return remainder === 10 ? 0 : remainder;
  };
  return digit(9) === Number(value[9]) && digit(10) === Number(value[10]);
}

export function normalizeIdentity(input: {
  fullName?: unknown;
  cpf?: unknown;
  phone?: unknown;
  consentVersion?: unknown;
}): { fullName: string; cpf: string; phone: string; consentVersion: string } | null {
  const fullName =
    typeof input.fullName === "string" ? input.fullName.trim().replace(/\s+/g, " ") : "";
  const cpf = digits(input.cpf);
  const rawPhone = digits(input.phone);
  const phone = canonicalBrazilianWhatsAppPhone(rawPhone) ?? "";
  if (
    fullName.length < 3 ||
    fullName.length > 160 ||
    !/[\p{L}]/u.test(fullName) ||
    !validCpf(cpf) ||
    !phone ||
    !SELF_REGISTRATION_CONSENT_VERSIONS.includes(input.consentVersion)
  )
    return null;
  return { fullName, cpf, phone, consentVersion: input.consentVersion as string };
}

export { sha256Hex as sha256 } from "./hash.ts";

export async function keyedDigest(
  secret: string,
  purpose: "cpf" | "phone" | "ip" | "otp",
  value: string,
) {
  const key = await crypto.subtle.importKey(
    "raw",
    encoder.encode(secret),
    { name: "HMAC", hash: "SHA-256" },
    false,
    ["sign"],
  );
  const mac = await crypto.subtle.sign(
    "HMAC",
    key,
    encoder.encode(`eva:self-registration:${purpose}:${value}`),
  );
  return hex(new Uint8Array(mac));
}

export async function signChallenge(challengeId: string, secret: string): Promise<string | null> {
  if (!UUID.test(challengeId) || secret.length < 32) return null;
  const key = await crypto.subtle.importKey(
    "raw",
    encoder.encode(secret),
    { name: "HMAC", hash: "SHA-256" },
    false,
    ["sign"],
  );
  const mac = await crypto.subtle.sign("HMAC", key, encoder.encode(challengeId));
  return `${challengeId}.${base64Url(new Uint8Array(mac))}`;
}

export async function validSignedChallenge(value: unknown, secret: string): Promise<string | null> {
  if (typeof value !== "string") return null;
  const [challengeId, signature, ...extra] = value.split(".");
  if (extra.length || !UUID.test(challengeId ?? "") || !/^[A-Za-z0-9_-]{43}$/.test(signature ?? ""))
    return null;
  const expectedToken = await signChallenge(challengeId, secret);
  if (!expectedToken) return null;
  const expected = expectedToken.split(".")[1];
  return constantTimeTextEqual(signature, expected) ? challengeId : null;
}

export function constantTimeTextEqual(left: string, right: string): boolean {
  if (left.length !== right.length) return false;
  let mismatch = 0;
  for (let index = 0; index < left.length; index += 1)
    mismatch |= left.charCodeAt(index) ^ right.charCodeAt(index);
  return mismatch === 0;
}

export function validUuid(value: unknown): value is string {
  return typeof value === "string" && UUID.test(value);
}

export function safePassword(password: unknown, cpf: string, phone: string): password is string {
  if (typeof password !== "string" || password.length < 12 || password.length > 1_024) return false;
  const normalize = (value: string) => value.toLocaleLowerCase("pt-BR").replace(/[^a-z0-9]/g, "");
  const candidate = normalize(password);
  return candidate !== normalize(cpf) && candidate !== normalize(phone);
}

export function requestIp(request: Request): string {
  // Trust only the edge-generated Cloudflare client address. X-Forwarded-For
  // may contain caller-supplied values; when the edge header is absent, use a
  // shared conservative rate-limit bucket rather than a spoofable fallback.
  return request.headers.get("cf-connecting-ip")?.trim() || "unknown";
}

function hex(bytes: Uint8Array): string {
  return Array.from(bytes, (byte) => byte.toString(16).padStart(2, "0")).join("");
}

function base64Url(bytes: Uint8Array): string {
  let binary = "";
  for (const byte of bytes) binary += String.fromCharCode(byte);
  return btoa(binary).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
}

/**
 * The registration Edges answer every refusal with the same neutral 202, so a
 * patient (or an attacker) cannot tell why. The operator still needs the
 * reason: one log line per decoy, with a fixed reason code and no request
 * data (no name, CPF, phone, hash or token).
 */
export function logRegistrationDecoy(step: "start" | "complete", reason: string): void {
  const code = /^[a-z0-9_]{2,64}$/.test(reason) ? reason : "unclassified";
  console.log(JSON.stringify({ event: "patient_registration_decoy", step, reason: code }));
  // Same reason code, counted for the C-Level health panel (no request data).
  countFailureInLedger({
    fn: `eva-patient-self-registration-${step}`,
    event: "patient_registration_decoy",
    reason: code,
    status: 202,
  });
}

/** Which identity rule failed, as a reason code; null when the identity is valid. */
export function identityRejection(input: {
  fullName?: unknown;
  cpf?: unknown;
  phone?: unknown;
  consentVersion?: unknown;
}): string | null {
  const fullName =
    typeof input.fullName === "string" ? input.fullName.trim().replace(/\s+/g, " ") : "";
  if (fullName.length < 3 || fullName.length > 160 || !/[\p{L}]/u.test(fullName))
    return "identity_name";
  if (!validCpf(digits(input.cpf))) return "identity_cpf";
  const rawPhone = digits(input.phone);
  if (!canonicalBrazilianWhatsAppPhone(rawPhone)) return `identity_phone_len_${rawPhone.length}`;
  if (!SELF_REGISTRATION_CONSENT_VERSIONS.includes(input.consentVersion))
    return "identity_consent_version";
  return null;
}

/** A refusal code from the database or Auth, kept only when it is a plain code. */
export function reasonCode(prefix: string, value: unknown): string {
  return typeof value === "string" && /^[a-z0-9_]{2,40}$/i.test(value)
    ? `${prefix}_${value.toLowerCase()}`
    : prefix;
}
