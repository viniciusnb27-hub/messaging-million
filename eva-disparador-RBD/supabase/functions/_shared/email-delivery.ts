import { secureEqual } from "./request-security.ts";
import { createResendEmailProvider } from "./providers/email.ts";
export { sha256Hex } from "./hash.ts";

export { EmailProviderError, type EmailProviderFailureCategory } from "./providers/email.ts";

export type EmailDeliveryStatus =
  | "pending"
  | "sending"
  | "accepted"
  | "delivered"
  | "bounced"
  | "complained"
  | "suppressed"
  | "failed"
  | "delivery_unknown"
  | "cancelled";

export type EmailRecipientInput = {
  email: string;
  name?: string | null;
  phone?: string | null;
  customVars?: Record<string, string> | null;
};

export type BrazilianGeography = {
  ddd: string | null;
  state: string | null;
  macroRegion: string | null;
};

const DDD_TO_STATE: Record<string, string> = {
  "11": "SP",
  "12": "SP",
  "13": "SP",
  "14": "SP",
  "15": "SP",
  "16": "SP",
  "17": "SP",
  "18": "SP",
  "19": "SP",
  "21": "RJ",
  "22": "RJ",
  "24": "RJ",
  "27": "ES",
  "28": "ES",
  "31": "MG",
  "32": "MG",
  "33": "MG",
  "34": "MG",
  "35": "MG",
  "37": "MG",
  "38": "MG",
  "41": "PR",
  "42": "PR",
  "43": "PR",
  "44": "PR",
  "45": "PR",
  "46": "PR",
  "47": "SC",
  "48": "SC",
  "49": "SC",
  "51": "RS",
  "53": "RS",
  "54": "RS",
  "55": "RS",
  "61": "DF/GO",
  "62": "GO",
  "63": "TO",
  "64": "GO",
  "65": "MT",
  "66": "MT",
  "67": "MS",
  "68": "AC",
  "69": "RO",
  "71": "BA",
  "73": "BA",
  "74": "BA",
  "75": "BA",
  "77": "BA",
  "79": "SE",
  "81": "PE",
  "82": "AL",
  "83": "PB",
  "84": "RN",
  "85": "CE",
  "86": "PI",
  "87": "PE",
  "88": "CE",
  "89": "PI",
  "91": "PA",
  "92": "AM",
  "93": "PA",
  "94": "PA",
  "95": "RR",
  "96": "AP",
  "97": "AM",
  "98": "MA",
  "99": "MA",
};

const NORTH = new Set(["AC", "AM", "AP", "PA", "RO", "RR", "TO"]);
const NORTHEAST = new Set(["AL", "BA", "CE", "MA", "PB", "PE", "PI", "RN", "SE"]);
const CENTRAL_WEST = new Set(["DF", "DF/GO", "GO", "MS", "MT"]);
const SOUTHEAST = new Set(["ES", "MG", "RJ", "SP"]);
const SOUTH = new Set(["PR", "RS", "SC"]);

export function normalizeEmail(value: string): string | null {
  const email = value.trim().toLowerCase();
  if (email.length > 320 || !/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(email)) return null;
  return email;
}

export function deriveBrazilianGeography(phone: string | null | undefined): BrazilianGeography {
  const digits = String(phone ?? "").replace(/\D/g, "");
  const local = digits.startsWith("55") && digits.length >= 12 ? digits.slice(2) : digits;
  const ddd = local.length >= 10 ? local.slice(0, 2) : null;
  const state = ddd ? (DDD_TO_STATE[ddd] ?? null) : null;
  const macroRegion = !state
    ? null
    : NORTH.has(state)
      ? "norte"
      : NORTHEAST.has(state)
        ? "nordeste"
        : CENTRAL_WEST.has(state)
          ? "centro-oeste"
          : SOUTHEAST.has(state)
            ? "sudeste"
            : SOUTH.has(state)
              ? "sul"
              : null;
  return { ddd, state, macroRegion };
}

export function renderEmailTemplate(
  template: string | null | undefined,
  recipient: EmailRecipientInput,
  unsubscribeUrl?: string,
): string {
  const normalizedEmail = normalizeEmail(recipient.email) ?? recipient.email.trim().toLowerCase();
  const variables: Record<string, string> = {
    nome: recipient.name?.trim() ?? "",
    name: recipient.name?.trim() ?? "",
    email: normalizedEmail,
    telefone: recipient.phone?.trim() ?? "",
    phone: recipient.phone?.trim() ?? "",
    unsubscribe_url: unsubscribeUrl ?? "",
    ...(recipient.customVars ?? {}),
  };
  return String(template ?? "").replace(/\{\{\s*([a-zA-Z0-9_]+)\s*\}\}/g, (_match, key: string) => {
    return variables[key] ?? "";
  });
}

export function plainTextFromHtml(html: string): string {
  return html
    .replace(/<\s*br\s*\/?>/gi, "\n")
    .replace(/<\s*\/p\s*>/gi, "\n\n")
    .replace(/<[^>]+>/g, " ")
    .replace(/&nbsp;/gi, " ")
    .replace(/&amp;/gi, "&")
    .replace(/&lt;/gi, "<")
    .replace(/&gt;/gi, ">")
    .replace(/\n{3,}/g, "\n\n")
    .replace(/[ \t]{2,}/g, " ")
    .trim();
}

/** Atalho mantido para os chamadores atuais; o envio mora em `providers/email.ts`. */
export async function sendResendEmail(input: {
  apiKey: string;
  from: string;
  replyTo?: string | null;
  to: string;
  subject: string;
  html: string;
  text: string;
  idempotencyKey: string;
  unsubscribeUrl?: string | null;
  oneClickUnsubscribeUrl?: string | null;
  tags?: Array<{ name: string; value: string }>;
}): Promise<{ providerMessageId: string | null }> {
  const { apiKey, ...message } = input;
  return createResendEmailProvider({ apiKey }).send(message);
}

function decodeBase64(value: string): Uint8Array {
  const binary = atob(value);
  return Uint8Array.from(binary, (character) => character.charCodeAt(0));
}

function encodeBase64(value: ArrayBuffer): string {
  return btoa(String.fromCharCode(...new Uint8Array(value)));
}

export async function verifyResendWebhookSignature(
  payload: string,
  headers: Headers,
  webhookSecret: string,
): Promise<boolean> {
  const id = headers.get("svix-id")?.trim();
  const timestamp = headers.get("svix-timestamp")?.trim();
  const signatureHeader = headers.get("svix-signature")?.trim();
  if (!id || !timestamp || !signatureHeader || !/^\d+$/.test(timestamp)) return false;

  const ageSeconds = Math.abs(Math.floor(Date.now() / 1000) - Number(timestamp));
  if (!Number.isFinite(ageSeconds) || ageSeconds > 5 * 60) return false;

  const secret = webhookSecret.replace(/^whsec_/, "");
  let keyBytes: Uint8Array;
  try {
    keyBytes = decodeBase64(secret);
  } catch {
    return false;
  }

  const signingKey = await crypto.subtle.importKey(
    "raw",
    keyBytes.buffer.slice(
      keyBytes.byteOffset,
      keyBytes.byteOffset + keyBytes.byteLength,
    ) as ArrayBuffer,
    { name: "HMAC", hash: "SHA-256" },
    false,
    ["sign"],
  );
  const signature = await crypto.subtle.sign(
    "HMAC",
    signingKey,
    new TextEncoder().encode(`${id}.${timestamp}.${payload}`),
  );
  const expected = encodeBase64(signature);
  const signatures = signatureHeader
    .split(/\s+/)
    .map((part) => part.split(",", 2))
    .filter(([version, value]) => version === "v1" && Boolean(value))
    .map(([, value]) => value!);

  for (const candidate of signatures) {
    if (await secureEqual(expected, candidate)) return true;
  }
  return false;
}

export function retryDelaySeconds(attemptCount: number): number {
  return Math.min(30 * 60, 30 * 2 ** Math.max(0, attemptCount - 1));
}
