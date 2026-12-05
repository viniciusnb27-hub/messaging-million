import { HttpError, fetchWithTimeout } from "./request-security.ts";
import { timingSafeEqualText } from "./hash.ts";
import type { SupabaseClient } from "https://esm.sh/@supabase/supabase-js@2.49.4";
import {
  evaluateSalvyDeviceDispatchReadiness,
  type SalvyDispatchDenial,
  type SalvyReadinessClient,
} from "./salvyDispatchReadiness.ts";

const SALVY_BASE_URL = "https://api.salvy.com.br/api/v2/virtual-phone-accounts";

function salvyToken(): string {
  const token = Deno.env.get("SALVY_API_TOKEN")?.trim();
  if (!token)
    throw new HttpError(503, "salvy_not_configured", "Integração Salvy não está configurada.");
  return token;
}

export async function salvyRequest(path: string, init: RequestInit = {}): Promise<unknown> {
  const response = await fetchWithTimeout(
    `${SALVY_BASE_URL}${path}`,
    {
      ...init,
      headers: {
        Authorization: `Bearer ${salvyToken()}`,
        "Content-Type": "application/json",
        ...(init.headers ?? {}),
      },
    },
    15000,
  );
  const raw = await response.text();
  let body: unknown = {};
  try {
    body = raw ? JSON.parse(raw) : {};
  } catch {
    body = {};
  }
  if (!response.ok) {
    const message =
      typeof body === "object" && body && "message" in body
        ? String((body as Record<string, unknown>).message)
        : "Falha ao comunicar com a Salvy.";
    throw new HttpError(
      response.status >= 500 ? 502 : response.status,
      "salvy_request_failed",
      message,
    );
  }
  return body;
}

async function hmacSha256Base64(secret: Uint8Array, value: string): Promise<string> {
  const key = await crypto.subtle.importKey(
    "raw",
    secret.buffer.slice(secret.byteOffset, secret.byteOffset + secret.byteLength) as ArrayBuffer,
    { name: "HMAC", hash: "SHA-256" },
    false,
    ["sign"],
  );
  const signature = await crypto.subtle.sign("HMAC", key, new TextEncoder().encode(value));
  return btoa(String.fromCharCode(...new Uint8Array(signature)));
}

/** Svix signs `${id}.${timestamp}.${body}` with a base64-encoded whsec_ key. */
export async function verifySalvyWebhook(request: Request, rawBody: string): Promise<void> {
  const configuredSecret = Deno.env.get("SALVY_WEBHOOK_SECRET")?.trim();
  if (!configuredSecret)
    throw new HttpError(503, "salvy_webhook_not_configured", "Webhook Salvy não está configurado.");
  const id = request.headers.get("svix-id");
  const timestamp = request.headers.get("svix-timestamp");
  const signatures = request.headers.get("svix-signature")?.split(" ") ?? [];
  if (!id || !timestamp || signatures.length === 0)
    throw new HttpError(401, "invalid_webhook_signature", "Assinatura do webhook ausente.");
  const receivedAt = Number(timestamp);
  if (!Number.isInteger(receivedAt) || Math.abs(Math.floor(Date.now() / 1000) - receivedAt) > 300)
    throw new HttpError(401, "stale_webhook", "Webhook expirado.");
  const encodedSecret = configuredSecret.replace(/^whsec_/, "");
  let secret: Uint8Array;
  try {
    secret = Uint8Array.from(atob(encodedSecret), (char) => char.charCodeAt(0));
  } catch {
    throw new HttpError(500, "invalid_webhook_secret", "Segredo do webhook Salvy inválido.");
  }
  const expected = await hmacSha256Base64(secret, `${id}.${timestamp}.${rawBody}`);
  const valid = signatures.some((value) => {
    const [, signature] = value.split(",", 2);
    return Boolean(signature) && timingSafeEqualText(expected, signature);
  });
  if (!valid)
    throw new HttpError(401, "invalid_webhook_signature", "Assinatura do webhook inválida.");
}

/**
 * Shared fail-closed gate for every send path using a Salvy-linked device.
 * Devices without a Salvy link pass; see salvyDispatchReadiness.ts.
 */
export async function assertSalvyDeviceDispatchReady(
  client: SupabaseClient,
  deviceId: string,
): Promise<void> {
  const readiness = await evaluateSalvyDeviceDispatchReadiness(
    client as unknown as SalvyReadinessClient,
    deviceId,
  );
  if (readiness.ready) return;
  throw new HttpError(readiness.status, readiness.code, SALVY_DENIAL_MESSAGES[readiness.code]);
}

const SALVY_DENIAL_MESSAGES: Record<SalvyDispatchDenial, string> = {
  salvy_dispatch_guard_unavailable: "Não foi possível validar o canal Salvy.",
  salvy_activation_guard_unavailable: "Não foi possível validar a ativação Salvy.",
  salvy_number_not_active: "O número Salvy vinculado ainda não está ativo.",
  salvy_activation_incomplete:
    "A ativação WhatsApp do número Salvy vinculado ainda não foi concluída.",
};
