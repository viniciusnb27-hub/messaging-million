import { Webhook } from "https://esm.sh/standardwebhooks@1.0.0";
import { createServiceClient, getDeviceCredentials } from "../_shared/request-security.ts";
import { sendText } from "../_shared/whatsappProvider.ts";
import { sha256, validUuid } from "../_shared/patient-self-registration.ts";
import { failureLogger, prefixedReason } from "../_shared/failure-log.ts";
import {
  patientAuthEmailProvider,
  sendPatientAuthCodeEmail,
} from "../_shared/patient-auth-code-email.ts";

const fail = failureLogger("eva-patient-auth-send-sms");

const MAX_HOOK_BODY_BYTES = 16_384;

async function readHookBody(request: Request): Promise<string | null> {
  if (Number(request.headers.get("content-length") ?? 0) > MAX_HOOK_BODY_BYTES) {
    await request.body?.cancel().catch(() => undefined);
    return null;
  }
  if (!request.body) return "";
  const reader = request.body.getReader();
  const bytes = new Uint8Array(MAX_HOOK_BODY_BYTES);
  let size = 0;
  try {
    while (true) {
      const part = await reader.read();
      if (part.done) break;
      if (part.value.byteLength > MAX_HOOK_BODY_BYTES - size) {
        await reader.cancel().catch(() => undefined);
        return null;
      }
      bytes.set(part.value, size);
      size += part.value.byteLength;
    }
    // Decode once, like Request.text(): preserve split UTF-8, BOM handling and
    // the exact text passed to Standard Webhooks without JSON normalization.
    const raw = new TextDecoder().decode(bytes.subarray(0, size));
    return new TextEncoder().encode(raw).length > MAX_HOOK_BODY_BYTES ? null : raw;
  } finally {
    reader.releaseLock();
  }
}

// Every non-200 answer names its reason in the function log (never the OTP or phone).
const reply = (status: number, reason?: string) => {
  if (status !== 200) fail("patient_auth_sms_hook_failed", reason ?? `http_${status}`, { status });
  return replyBody(status);
};
const replyBody = (status: number) =>
  new Response(
    status === 200
      ? "{}"
      : JSON.stringify({
          error: { http_code: status, message: "patient_auth_delivery_unavailable" },
        }),
    { status, headers: { "content-type": "application/json", "cache-control": "no-store" } },
  );

function copyCodeByEmail(to: string, code: string, hookHash: string) {
  const email = patientAuthEmailProvider((name) => Deno.env.get(name));
  if (!email) return;
  const task = sendPatientAuthCodeEmail({
    ...email,
    to,
    code,
    kind: "copy",
    idempotencyKey: `patient-auth-email-copy:${hookHash}`,
  }).catch((error) => {
    fail("patient_auth_sms_email_copy_failed", prefixedReason("send", error), {
      message: "A cópia do código por e-mail não foi enviada; o WhatsApp não foi afetado.",
    });
    return false;
  });
  const runtime = (globalThis as { EdgeRuntime?: { waitUntil: (task: Promise<unknown>) => void } })
    .EdgeRuntime;
  try {
    runtime?.waitUntil?.(task);
  } catch {
    // The task already runs; waitUntil only keeps the runtime alive for it.
  }
}

// This hook forwards Auth's OTP unchanged. It never issues its own credential,
// accepts arbitrary recipients, logs OTPs, or falls back to the CRM sender.
export async function handlePatientSendSms(request: Request): Promise<Response> {
  if (
    request.method !== "POST" ||
    request.headers.has("origin") ||
    Deno.env.get("EVA_PATIENT_AUTH_ENABLED") !== "true"
  )
    return reply(
      403,
      request.method !== "POST"
        ? "method_not_allowed"
        : request.headers.has("origin")
          ? "browser_origin"
          : "patient_auth_disabled",
    );
  const secret = Deno.env.get("EVA_PATIENT_AUTH_SEND_SMS_HOOK_SECRET")?.replace(/^v1,/, "");
  if (!secret) return reply(503, "hook_secret_missing");
  try {
    const raw = await readHookBody(request);
    if (raw === null) return reply(400, "body_limit");
    const webhookId = request.headers.get("webhook-id");
    if (!webhookId || webhookId.length > 256) return reply(401, "webhook_id_invalid");
    // Standard Webhooks checks the HMAC and signed timestamp (five minutes).
    const event = new Webhook(secret).verify(raw, Object.fromEntries(request.headers)) as {
      user?: { id?: string; phone?: string };
      sms?: { otp?: string };
    };
    const userId = event.user?.id,
      phone = event.user?.phone,
      otp = event.sms?.otp;
    if (
      !validUuid(userId) ||
      typeof phone !== "string" ||
      !/^\+?\d{10,15}$/.test(phone) ||
      typeof otp !== "string" ||
      !/^\d{6}$/.test(otp)
    )
      return reply(
        400,
        !validUuid(userId)
          ? "user_id_invalid"
          : typeof phone !== "string" || !/^\+?\d{10,15}$/.test(phone)
            ? "phone_format"
            : "otp_format",
      );
    const service = createServiceClient();
    const hookHash = await sha256(webhookId);
    const { data: route, error } = await service.rpc("eva_patient_auth_command", {
      p_action: "hook_claim",
      p_payload: { hook_id_hash: hookHash, user_id: userId, phone },
    });
    if (error || !validUuid(route?.device_id) || !validUuid(route?.outbox_id))
      return reply(
        403,
        error
          ? prefixedReason("hook_claim_error", error)
          : !validUuid(route?.device_id)
            ? "hook_claim_no_device"
            : "hook_claim_no_outbox",
      );
    let confirmed = false,
      ambiguous = false,
      messageId: string | null = null;
    try {
      const credentials = await getDeviceCredentials(service, route.device_id);
      if (!credentials.instance_token) throw new Error("route_unavailable");
      const device = {
        ...credentials,
        id: route.device_id,
        provider: "uazapi",
        api_url: credentials.api_url ?? route.api_url,
        instance_name: route.instance_name,
      };
      const result = await sendText(
        device,
        phone,
        `Seu código de acesso ao Portal MobiMedical é ${otp}. Use-o somente na tela de acesso. Não compartilhe este código.`,
        { requestTimeoutMs: 2500, presenceDelayMs: 0 },
      );
      messageId = result.messageId ?? null;
      confirmed = Boolean(messageId);
    } catch (sendError) {
      /* Ambiguous delivery is not success and must not be re-sent. */
      // Timeout, network loss or an answer without message id: the provider may
      // well have delivered the message (the first message to a new number often
      // takes longer than the 2.5 s budget).
      ambiguous = (sendError as { outcome?: unknown } | null)?.outcome === "unknown";
      fail("patient_auth_sms_whatsapp_send_failed", prefixedReason("send", sendError), {
        context: { device_id: route.device_id },
      });
    }
    // Same code, also to the confirmed e-mail of the account, only as a copy:
    // the database adds the address when the account has one and the flag is
    // on. Never delays or decides the WhatsApp answer (Auth waits 5 s).
    if (confirmed && typeof route.email === "string") copyCodeByEmail(route.email, otp, hookHash);
    const { data: recorded, error: recordError } = await service.rpc("eva_patient_auth_command", {
      p_action: "hook_finish",
      p_payload: { hook_id_hash: hookHash, confirmed, message_id: messageId },
    });
    // Auth stores the OTP only when this hook answers 200. On an ambiguous send
    // (recorded above as delivery_unknown, challenge FAILED) a non-200 answer
    // made the code the patient already received unusable: the first code was
    // always refused and only the resend worked. Answering 200 lets Auth keep
    // the code it generated; nothing is re-sent, and the database still decides
    // whether that ambiguous challenge may be verified (Auth remains the only
    // OTP verifier). A definite provider refusal still answers 503.
    return !recordError && recorded?.completed === true && (confirmed || ambiguous)
      ? reply(200)
      : reply(
          503,
          recordError
            ? prefixedReason("hook_finish_error", recordError)
            : !confirmed
              ? "delivery_unconfirmed"
              : "hook_finish_not_completed",
        );
  } catch (error) {
    return reply(401, prefixedReason("signature_or_exception", error));
  }
}

if (import.meta.main) Deno.serve(handlePatientSendSms);
