import {
  createServiceClient,
  getDeviceCredentials,
  HttpError,
  requireInternalOrServiceRoleRequest,
} from "../_shared/request-security.ts";
import { sendText } from "../_shared/whatsappProvider.ts";
import { validUuid } from "../_shared/patient-self-registration.ts";
import { failureLogger, prefixedReason } from "../_shared/failure-log.ts";

const fail = failureLogger("eva-patient-auth-notify");

const reply = (status: number, body: Record<string, unknown> = {}) =>
  new Response(JSON.stringify(body), {
    status,
    headers: { "content-type": "application/json", "cache-control": "no-store" },
  });

const WHEN = new Intl.DateTimeFormat("pt-BR", {
  timeZone: "America/Sao_Paulo",
  day: "2-digit",
  month: "2-digit",
  year: "numeric",
  hour: "2-digit",
  minute: "2-digit",
});

/** Fixed PT-BR text: never contains the PIN, a code, the CPF or a link. */
export function patientAuthNoticeText(kind: string, createdAt: string): string | null {
  const at = Date.parse(createdAt);
  if (!Number.isFinite(at)) return null;
  const when = WHEN.format(new Date(at)).replace(", ", " às ");
  if (kind === "NEW_DEVICE_LOGIN")
    return `Portal MobiMedical: houve um novo acesso à sua conta com CPF e PIN em ${when}. Se não foi você, entre pelo código do WhatsApp e use “Esqueci meu PIN” para criar outro.`;
  if (kind === "PIN_RESET")
    return `Portal MobiMedical: o PIN da sua conta foi trocado em ${when} e os outros aparelhos foram desconectados. Se não foi você, entre pelo código do WhatsApp e crie um novo PIN.`;
  return null;
}

// Called only by the patient BFF (service credential) with a queued notice id.
// The database decides recipient, sender device and text kind; a replay or an
// unknown id sends nothing. Ambiguous delivery is recorded and never retried.
export async function handlePatientAuthNotify(request: Request): Promise<Response> {
  if (request.method !== "POST" || Deno.env.get("EVA_PATIENT_AUTH_ENABLED") !== "true")
    return reply(404);
  try {
    await requireInternalOrServiceRoleRequest(request);
  } catch (error) {
    const status = error instanceof HttpError ? error.status : 401;
    fail("patient_auth_notice_rejected", prefixedReason("auth", error), { status });
    return reply(status);
  }
  let noticeId: unknown;
  try {
    const raw = await request.text();
    if (raw.length > 1_024) {
      fail("patient_auth_notice_rejected", "body_limit", { status: 400 });
      return reply(400);
    }
    noticeId = (JSON.parse(raw) as { noticeId?: unknown })?.noticeId;
  } catch {
    fail("patient_auth_notice_rejected", "invalid_json", { status: 400 });
    return reply(400);
  }
  if (!validUuid(noticeId)) {
    fail("patient_auth_notice_rejected", "notice_id_invalid", { status: 400 });
    return reply(400);
  }
  const service = createServiceClient();
  const { data: claim, error } = await service.rpc("eva_patient_auth_command", {
    p_action: "notice_claim",
    p_payload: { notice_id: noticeId },
  });
  if (error) {
    fail("patient_auth_notice_failed", prefixedReason("notice_claim_error", error), {
      status: 503,
    });
    return reply(503);
  }
  if (!validUuid(claim?.device_id)) {
    fail("patient_auth_notice_skipped", "no_sender_device", { status: 200 });
    return reply(200, { sent: false });
  }
  const text =
    typeof claim.kind === "string" && typeof claim.created_at === "string"
      ? patientAuthNoticeText(claim.kind, claim.created_at)
      : null;
  let confirmed = false,
    messageId: string | null = null;
  try {
    if (!text || typeof claim.phone !== "string") throw new Error("notice_invalid");
    const credentials = await getDeviceCredentials(service, claim.device_id);
    if (!credentials.instance_token) throw new Error("route_unavailable");
    const device = {
      ...credentials,
      id: claim.device_id,
      provider: "uazapi",
      api_url: credentials.api_url ?? claim.api_url,
      instance_name: claim.instance_name,
    };
    const result = await sendText(device, claim.phone, text, {
      requestTimeoutMs: 5_000,
      presenceDelayMs: 0,
    });
    messageId = result.messageId ?? null;
    confirmed = Boolean(messageId);
  } catch (sendError) {
    /* Recorded below as not confirmed. */
    fail("patient_auth_notice_whatsapp_send_failed", prefixedReason("send", sendError), {
      context: { device_id: claim.device_id },
    });
  }
  const { error: finishError } = await service.rpc("eva_patient_auth_command", {
    p_action: "notice_finish",
    p_payload: { notice_id: noticeId, confirmed, message_id: messageId },
  });
  if (finishError)
    fail("patient_auth_notice_failed", prefixedReason("notice_finish_error", finishError));
  return reply(200, { sent: confirmed });
}

if (import.meta.main) Deno.serve(handlePatientAuthNotify);
