import { createCipheriv, createDecipheriv, createHash, createHmac, randomBytes } from "node:crypto";

/** Server-only: a PIN is never a Supabase password or an encryption key. */
export function isPatientPin(value: unknown): value is string {
  return typeof value === "string" && /^\d{4}$/.test(value);
}

export function newBrowserToken(): string {
  return randomBytes(32).toString("base64url");
}

export function hashBrowserToken(value: string): string {
  return createHash("sha256").update(value).digest("hex");
}

export function patientAuthDigest(pepper: string, purpose: string, value: string): string {
  if (pepper.length < 32) throw new Error("patient_auth_configuration");
  return createHmac("sha256", pepper)
    .update(`eva:patient-auth:v1:${purpose}:${value}`)
    .digest("hex");
}

export type NativePatientSession = {
  access_token: string;
  refresh_token: string;
  expires_at: number;
};

function encryptionKey(key: string): Buffer {
  if (!/^[A-Za-z0-9+/]{43}=$/.test(key)) throw new Error("patient_auth_configuration");
  const bytes = Buffer.from(key, "base64");
  if (bytes.length !== 32) throw new Error("patient_auth_configuration");
  return bytes;
}

export function sealNativeSession(
  session: NativePatientSession,
  key: string,
  binding: string,
): string {
  const nonce = randomBytes(12);
  const cipher = createCipheriv("aes-256-gcm", encryptionKey(key), nonce);
  cipher.setAAD(Buffer.from(`eva:patient-auth:v1:${binding}`));
  const encrypted = Buffer.concat([cipher.update(JSON.stringify(session), "utf8"), cipher.final()]);
  return [
    "v1",
    nonce.toString("base64url"),
    cipher.getAuthTag().toString("base64url"),
    encrypted.toString("base64url"),
  ].join(".");
}

export function openNativeSession(
  sealed: string,
  key: string,
  binding: string,
): NativePatientSession {
  const [version, nonce, tag, ciphertext, extra] = sealed.split(".");
  if (version !== "v1" || extra || !nonce || !tag || !ciphertext)
    throw new Error("patient_auth_session_invalid");
  const decipher = createDecipheriv(
    "aes-256-gcm",
    encryptionKey(key),
    Buffer.from(nonce, "base64url"),
  );
  decipher.setAAD(Buffer.from(`eva:patient-auth:v1:${binding}`));
  decipher.setAuthTag(Buffer.from(tag, "base64url"));
  const decoded: unknown = JSON.parse(
    Buffer.concat([
      decipher.update(Buffer.from(ciphertext, "base64url")),
      decipher.final(),
    ]).toString("utf8"),
  );
  if (!decoded || typeof decoded !== "object") throw new Error("patient_auth_session_invalid");
  const value = decoded as NativePatientSession;
  if (
    typeof value.access_token !== "string" ||
    typeof value.refresh_token !== "string" ||
    !Number.isFinite(value.expires_at)
  )
    throw new Error("patient_auth_session_invalid");
  return value;
}

/** AES-256-GCM seal of a server-only JSON value (the mobile BFF cookie jar). */
export function sealPatientValue(value: unknown, key: string, binding: string): string {
  const nonce = randomBytes(12);
  const cipher = createCipheriv("aes-256-gcm", encryptionKey(key), nonce);
  cipher.setAAD(Buffer.from(`eva:patient-mobile:v1:${binding}`));
  const encrypted = Buffer.concat([cipher.update(JSON.stringify(value), "utf8"), cipher.final()]);
  return [
    "m1",
    nonce.toString("base64url"),
    cipher.getAuthTag().toString("base64url"),
    encrypted.toString("base64url"),
  ].join(".");
}

export function openPatientValue(sealed: string, key: string, binding: string): unknown {
  const [version, nonce, tag, ciphertext, extra] = sealed.split(".");
  if (version !== "m1" || extra || !nonce || !tag || !ciphertext)
    throw new Error("patient_mobile_value_invalid");
  const decipher = createDecipheriv(
    "aes-256-gcm",
    encryptionKey(key),
    Buffer.from(nonce, "base64url"),
  );
  decipher.setAAD(Buffer.from(`eva:patient-mobile:v1:${binding}`));
  decipher.setAuthTag(Buffer.from(tag, "base64url"));
  return JSON.parse(
    Buffer.concat([
      decipher.update(Buffer.from(ciphertext, "base64url")),
      decipher.final(),
    ]).toString("utf8"),
  );
}
