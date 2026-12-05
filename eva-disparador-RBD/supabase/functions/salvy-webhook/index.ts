import { createClient } from "https://esm.sh/@supabase/supabase-js@2.49.4";
import { verifySalvyWebhook } from "../_shared/salvy.ts";
import { recordSalvySms } from "../_shared/salvy-private-store.ts";
import { resolveSalvyWebhookResourceId } from "../_shared/salvyWebhook.ts";
import { sha256Hex } from "../_shared/hash.ts";

function db() {
  const url = Deno.env.get("SUPABASE_URL")?.trim();
  const key = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")?.trim();
  if (!url || !key) throw new Error("missing_supabase_configuration");
  return createClient(url, key);
}

function json(status: number, body: unknown): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { "content-type": "application/json; charset=utf-8" },
  });
}

function valueAt(payload: unknown, paths: string[][]): string | null {
  for (const path of paths) {
    let current: unknown = payload;
    for (const key of path) {
      if (!current || typeof current !== "object") {
        current = null;
        break;
      }
      current = (current as Record<string, unknown>)[key];
    }
    if (typeof current === "string" && current.trim()) return current.trim();
  }
  return null;
}

function hasWhatsappCode(payload: unknown): boolean {
  return Boolean(
    valueAt(payload, [
      ["data", "detections", "whatsapp", "verificationCode"],
      ["detections", "whatsapp", "verificationCode"],
      ["data", "verificationCode"],
    ]),
  );
}

function redactedPayload(
  payload: unknown,
  providerResourceId: string | null,
  codePresent: boolean,
) {
  return {
    event: "sms.received",
    providerResourceId,
    receivedAt: valueAt(payload, [["receivedAt"], ["data", "receivedAt"]]),
    service: valueAt(payload, [["service"], ["data", "service"]]),
    verificationCodePresent: codePresent,
  };
}

Deno.serve(async (request) => {
  if (request.method !== "POST") return json(405, { ok: false, error: "method_not_allowed" });

  try {
    const rawBody = await request.text();
    await verifySalvyWebhook(request, rawBody);
    const eventId = request.headers.get("svix-id")?.trim();
    if (!eventId) return json(401, { ok: false, error: "invalid_webhook_signature" });

    const payload = JSON.parse(rawBody) as unknown;
    const eventType = valueAt(payload, [["type"], ["event"], ["data", "type"]]) ?? "sms.received";
    if (eventType !== "sms.received") return json(200, { ok: true, ignored: "unsupported_event" });

    const providerResourceId = resolveSalvyWebhookResourceId(payload);
    const codePresent = hasWhatsappCode(payload);
    // Inbox, inventory lookup and activation update are one transaction in the
    // RPC; a retry with the same svix-id answers duplicate.
    const outcome = await recordSalvySms(db(), {
      providerEventId: eventId,
      eventType,
      providerResourceId,
      verificationCodePresent: codePresent,
      payloadRedacted: redactedPayload(payload, providerResourceId, codePresent),
      bodySha256: await sha256Hex(rawBody),
    });
    if (outcome === "duplicate") return json(200, { ok: true, duplicate: true });
    if (outcome !== "sms_received") return json(202, { ok: true, ignored: outcome });
    return json(200, { ok: true, accepted: true, activationStatus: "sms_received" });
  } catch (error) {
    const status =
      error && typeof error === "object" && "status" in error
        ? Number((error as { status: number }).status)
        : 500;
    return json(status >= 400 && status <= 599 ? status : 500, {
      ok: false,
      error:
        error && typeof error === "object" && "code" in error
          ? String((error as { code: string }).code)
          : "webhook_processing_failed",
    });
  }
});
