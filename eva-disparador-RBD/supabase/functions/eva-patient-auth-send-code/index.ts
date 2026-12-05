import {
  createServiceClient,
  getDeviceCredentials,
  HttpError,
  requireInternalOrServiceRoleRequest,
} from "../_shared/request-security.ts";
import { sendText } from "../_shared/whatsappProvider.ts";
import { sha256, validUuid } from "../_shared/patient-self-registration.ts";
import { failureLogger, prefixedReason } from "../_shared/failure-log.ts";
import {
  patientAuthEmailProvider,
  sendPatientAuthCodeEmail,
} from "../_shared/patient-auth-code-email.ts";

const fail = failureLogger("eva-patient-auth-send-code");

const reply = (status: number, body: Record<string, unknown> = {}) =>
  new Response(JSON.stringify(body), {
    status,
    headers: { "content-type": "application/json", "cache-control": "no-store" },
  });

/** Fixed PT-BR text for the phone confirmation code. */
export function patientPhoneEnrollText(code: string): string {
  return `Seu código para confirmar este celular no Portal MobiMedical é ${code}. Use-o somente na tela do portal. Não compartilhe este código.`;
}

/** Fixed PT-BR texts of the phone change (20261031232930). Never a link; the code only in CODE_*. */
export function patientPhoneChangeText(
  target: "CODE_OLD" | "CODE_NEW" | "NOTICE_OLD" | "NOTICE_NEW",
  code: string | null,
  newHint: string,
): string {
  if (target === "CODE_OLD")
    return `Portal MobiMedical: pediram a troca do número da sua conta. Se foi você, o código para confirmar é ${code}. Use-o somente na tela do portal. Se não foi você, não passe este código a ninguém e troque o seu PIN.`;
  if (target === "CODE_NEW")
    return `Seu código para cadastrar este número no Portal MobiMedical é ${code}. Use-o somente na tela do portal. Não compartilhe este código.`;
  if (target === "NOTICE_OLD")
    return `Portal MobiMedical: o número da sua conta foi trocado para o final ${newHint}. Este número deixou de ser o cadastrado. Se não foi você, fale com a gente agora.`;
  return `Portal MobiMedical: este número agora é o WhatsApp cadastrado da sua conta. Se não foi você, fale com a gente agora.`;
}

const PHONE_CHANGE_TARGETS = new Set(["CODE_OLD", "CODE_NEW", "NOTICE_OLD", "NOTICE_NEW"]);

type Body = { kind?: unknown; tokenHash?: unknown; code?: unknown; target?: unknown };

// Called only by the patient BFF (service credential), right after the
// database reserved the code. The database decides the recipient: the
// confirmed e-mail of an old account without phone ("email"), or the phone
// the signed-in patient is confirming ("phone"). A replay sends nothing.
// Never logs the code, the e-mail or the phone.
export async function handlePatientAuthSendCode(request: Request): Promise<Response> {
  if (request.method !== "POST" || Deno.env.get("EVA_PATIENT_AUTH_ENABLED") !== "true")
    return reply(404);
  try {
    await requireInternalOrServiceRoleRequest(request);
  } catch (error) {
    const status = error instanceof HttpError ? error.status : 401;
    fail("patient_auth_code_rejected", prefixedReason("auth", error), {
      status,
      message:
        "Pedido de envio de código recusado: só o servidor do portal pode chamar esta função.",
    });
    return reply(status);
  }
  let body: Body;
  try {
    const raw = await request.text();
    if (raw.length > 1_024) return reply(400);
    body = JSON.parse(raw) as Body;
  } catch {
    return reply(400);
  }
  const { kind, tokenHash, code, target } = body ?? {};
  if (kind === "phone_change") return sendPhoneChange(tokenHash, code, target);
  if (
    (kind !== "email" && kind !== "phone") ||
    typeof tokenHash !== "string" ||
    !/^[0-9a-f]{64}$/.test(tokenHash) ||
    typeof code !== "string" ||
    !/^\d{6}$/.test(code)
  ) {
    fail("patient_auth_code_rejected", "body_invalid", {
      status: 400,
      message: "Pedido de envio de código com dados inválidos; nada foi enviado.",
    });
    return reply(400);
  }
  const service = createServiceClient();
  const claimAction = kind === "email" ? "email_claim" : "phone_enroll_claim";
  const finishAction = kind === "email" ? "email_finish" : "phone_enroll_finish";
  const { data: claim, error } = await service.rpc("eva_patient_auth_command", {
    p_action: claimAction,
    p_payload: { token_hash: tokenHash },
  });
  if (error) {
    fail("patient_auth_code_failed", prefixedReason(`${claimAction}_error`, error), {
      message: "O banco não reservou o envio do código; o paciente pode pedir outro em 1 minuto.",
      status: 503,
    });
    return reply(503);
  }
  let confirmed = false,
    messageId: string | null = null;
  if (kind === "email") {
    if (typeof claim?.email !== "string") return reply(200, { sent: false });
    const email = patientAuthEmailProvider((name) => Deno.env.get(name));
    try {
      if (!email) throw new Error("email_provider_unconfigured");
      confirmed = await sendPatientAuthCodeEmail({
        ...email,
        to: claim.email,
        code,
        kind: "login",
        idempotencyKey: `patient-auth-email:${await sha256(tokenHash)}`,
      });
    } catch (sendError) {
      fail("patient_auth_code_email_send_failed", prefixedReason("send", sendError), {
        message:
          "O e-mail com o código não foi confirmado pelo provedor; confira RESEND_API_KEY e EVA_PATIENT_AUTH_EMAIL_FROM.",
      });
    }
  } else {
    if (!validUuid(claim?.device_id) || typeof claim?.phone !== "string")
      return reply(200, { sent: false });
    try {
      const credentials = await getDeviceCredentials(service, claim.device_id);
      if (!credentials.instance_token) throw new Error("route_unavailable");
      const device = {
        ...credentials,
        id: claim.device_id,
        provider: "uazapi",
        api_url: credentials.api_url ?? claim.api_url,
        instance_name: claim.instance_name,
      };
      const result = await sendText(device, claim.phone, patientPhoneEnrollText(code), {
        requestTimeoutMs: 5_000,
        presenceDelayMs: 0,
      });
      messageId = result.messageId ?? null;
      confirmed = Boolean(messageId);
    } catch (sendError) {
      fail("patient_auth_code_whatsapp_send_failed", prefixedReason("send", sendError), {
        message:
          "O WhatsApp com o código do celular não foi confirmado; o paciente pode pedir outro.",
        context: { device_id: claim.device_id },
      });
    }
  }
  const { error: finishError } = await service.rpc("eva_patient_auth_command", {
    p_action: finishAction,
    p_payload: { token_hash: tokenHash, confirmed, message_id: messageId },
  });
  if (finishError)
    fail("patient_auth_code_failed", prefixedReason(`${finishAction}_error`, finishError), {
      message: "O envio do código aconteceu, mas o banco não registrou o resultado.",
    });
  return reply(200, { sent: confirmed });
}

/**
 * Phone change (flag eva.troca_numero_otp_duplo): one code to the current safe number, one to
 * the new number, and the notice to both after the change. The database picks the number and
 * the sender chip; the WhatsApp transactional lane of F7 (reason troca_numero) must allow the
 * send, otherwise nothing goes out and the delivery is recorded as not confirmed.
 */
async function sendPhoneChange(tokenHash: unknown, code: unknown, target: unknown) {
  const isCode = target === "CODE_OLD" || target === "CODE_NEW";
  if (
    typeof tokenHash !== "string" ||
    !/^[0-9a-f]{64}$/.test(tokenHash) ||
    typeof target !== "string" ||
    !PHONE_CHANGE_TARGETS.has(target) ||
    (isCode ? typeof code !== "string" || !/^\d{6}$/.test(code) : code !== undefined)
  ) {
    fail("patient_auth_code_rejected", "phone_change_body_invalid", {
      status: 400,
      message: "Pedido de envio da troca de número com dados inválidos; nada foi enviado.",
    });
    return reply(400);
  }
  const service = createServiceClient();
  const { data: claim, error } = await service.rpc("eva_patient_auth_command", {
    p_action: "phone_change_claim",
    p_payload: { token_hash: tokenHash, target },
  });
  if (error) {
    fail("patient_auth_code_failed", prefixedReason("phone_change_claim_error", error), {
      message: "O banco não reservou o envio da troca de número.",
      status: 503,
    });
    return reply(503);
  }
  if (!validUuid(claim?.device_id) || typeof claim?.phone !== "string")
    return reply(200, { sent: false });
  let confirmed = false,
    messageId: string | null = null;
  try {
    const { data: gate, error: gateError } = await service.rpc("eva_whatsapp_transactional_gate", {
      p_device_id: claim.device_id,
      p_destination: claim.phone,
      p_reason: "troca_numero",
      p_origin: "sistema",
      p_outbox_id: validUuid(claim.outbox_id) ? claim.outbox_id : null,
    });
    if (gateError || (gate as { allowed?: unknown } | null)?.allowed !== true)
      throw new Error("transactional_lane_refused");
    const credentials = await getDeviceCredentials(service, claim.device_id);
    if (!credentials.instance_token) throw new Error("route_unavailable");
    const device = {
      ...credentials,
      id: claim.device_id,
      provider: "uazapi",
      api_url: credentials.api_url ?? claim.api_url,
      instance_name: claim.instance_name,
    };
    const text = patientPhoneChangeText(
      target as "CODE_OLD" | "CODE_NEW" | "NOTICE_OLD" | "NOTICE_NEW",
      isCode ? (code as string) : null,
      typeof claim.new_hint === "string" ? claim.new_hint.slice(-4) : "",
    );
    const result = await sendText(device, claim.phone, text, {
      requestTimeoutMs: 5_000,
      presenceDelayMs: 0,
    });
    messageId = result.messageId ?? null;
    confirmed = Boolean(messageId);
  } catch (sendError) {
    fail("patient_auth_code_whatsapp_send_failed", prefixedReason("phone_change_send", sendError), {
      message: "O WhatsApp da troca de número não foi confirmado; nada mudou na conta.",
      context: { device_id: claim.device_id },
    });
  }
  const { error: finishError } = await service.rpc("eva_patient_auth_command", {
    p_action: "phone_change_finish",
    p_payload: { token_hash: tokenHash, target, confirmed, message_id: messageId },
  });
  if (finishError)
    fail("patient_auth_code_failed", prefixedReason("phone_change_finish_error", finishError), {
      message: "O envio da troca de número aconteceu, mas o banco não registrou o resultado.",
    });
  return reply(200, { sent: confirmed });
}

if (import.meta.main) Deno.serve(handlePatientAuthSendCode);
