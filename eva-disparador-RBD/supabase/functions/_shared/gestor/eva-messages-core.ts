// Núcleo do envio de mensagens do GestorFlow pela EVA (WhatsApp e e-mail,
// inclusive códigos de acesso), no mesmo processo e no mesmo banco.
//
// Portado do receptor super-gestor-messages do PR 575
// (cruzeiro/eva-ponte:supabase/functions/super-gestor-messages/handler.ts), sem
// a parte S2S: no projeto da EVA o GestorFlow não chama um endpoint assinado,
// chama direto, com o service_role, as RPCs public.sg_resolve_message_sender,
// public.sg_begin_message_delivery e public.sg_finish_message_delivery
// (migration 20261023144500). Mesmas regras do PR 575:
// - a chave da EVA SG_MESSAGES_OUTBOUND_ENABLED precisa ser "true";
// - só sai pelo remetente que o dono da EVA vinculou à empresa (WhatsApp da
//   própria empresa ou e-mail verificado), com a chave de efeito externo da
//   empresa ligada;
// - opt-out (SUPPRESSED) e a liberação global do WhatsApp da EVA (ou destino
//   de teste autorizado: DESTINATION_NOT_ALLOWED) são decididos no banco;
// - a EVA nunca finge entrega: sem remetente configurado, recusa e nada sai.
// As respostas têm o mesmo status e corpo do receptor, para quem chama
// continuar classificando igual.
//
// Sem imports remotos: eva-messages.ts liga o banco e os provedores reais.
import { canonicalBrazilianWhatsAppPhone } from "../phone.ts";
import { hmacSha256Hex, sha256Hex } from "../hash.ts";

type RpcResult = { data: unknown; error: unknown };
export type MessagesDb = {
  rpc: (name: string, args: Record<string, unknown>) => PromiseLike<RpcResult>;
};

export const MESSAGES_OUTBOUND_ENV = "SG_MESSAGES_OUTBOUND_ENABLED";

export type Channel = "WHATSAPP" | "EMAIL";
export type Category = "TRANSACTIONAL" | "COLLECTION" | "ACCESS_CODE";

/** Falha do provedor, separada por se a mensagem pode ter saído da EVA. */
export class DeliveryFailure extends Error {
  constructor(
    /** retryable: não saiu, pode repetir; rejected: o provedor recusou;
     *  unknown: pode ter saído, nunca repetir sozinho. */
    public readonly outcome: "retryable" | "rejected" | "unknown",
    public readonly code: string,
  ) {
    super("Message delivery failed.");
    this.name = "DeliveryFailure";
  }
}

export type WhatsAppSendInput = {
  deviceId: string;
  deviceProvider: string;
  instanceName: string;
  to: string;
  text: string;
};

export type EmailSendInput = {
  from: string;
  replyTo: string | null;
  to: string;
  subject: string;
  html: string;
  text: string;
  idempotencyKey: string;
  tags: Array<{ name: string; value: string }>;
};

export type MessagesDependencies = {
  db: MessagesDb;
  getEnv: (name: string) => string | undefined;
  sendWhatsApp: (input: WhatsAppSendInput) => Promise<{ messageId: string }>;
  sendEmail: (input: EmailSendInput) => Promise<{ messageId: string }>;
  log?: (event: string, context: Record<string, unknown>) => void;
};

export type MessageRequest = {
  tenantSlug: string;
  organizationId: string;
  messageId: string | null;
  idempotencyKey: string;
  channel: Channel;
  category: Category;
  to: string;
  text: string | null;
  subject: string | null;
  html: string | null;
  accessCode: { code: string; expiresInMinutes: number } | null;
  traceId: string | null;
};

const SLUG = /^[a-z0-9]+(?:-[a-z0-9]+)*$/;
const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;
const IDEMPOTENCY_KEY = /^[A-Za-z0-9:._-]{8,200}$/;
const EMAIL = /^[^\s@]+@[^\s@]+\.[^\s@]+$/;
const ALLOWED_KEYS = new Set([
  "tenant_slug",
  "organization_id",
  "message_id",
  "idempotency_key",
  "channel",
  "category",
  "to",
  "text",
  "subject",
  "html",
  "access_code",
  "trace_id",
]);

/** Pedido fora do contrato. */
export class InvalidMessageRequest extends Error {
  constructor() {
    super("Pedido de mensagem inválido.");
    this.name = "InvalidMessageRequest";
  }
}

function invalid(): never {
  throw new InvalidMessageRequest();
}

function optionalString(value: unknown, min: number, max: number): string | null {
  if (value === undefined || value === null) return null;
  if (typeof value !== "string") invalid();
  const trimmed = value.trim();
  if (trimmed.length < min || trimmed.length > max) invalid();
  return trimmed;
}

/** Parser estrito: chave desconhecida, tipo errado ou canal misturado falham. */
export function parseMessageRequest(value: unknown): MessageRequest {
  if (!value || typeof value !== "object" || Array.isArray(value)) invalid();
  const body = value as Record<string, unknown>;
  for (const key of Object.keys(body)) if (!ALLOWED_KEYS.has(key)) invalid();

  const tenantSlug = typeof body.tenant_slug === "string" ? body.tenant_slug : "";
  const organizationId = typeof body.organization_id === "string" ? body.organization_id : "";
  const idempotencyKey = typeof body.idempotency_key === "string" ? body.idempotency_key : "";
  if (!SLUG.test(tenantSlug) || tenantSlug.length > 64) invalid();
  if (!UUID.test(organizationId) || !IDEMPOTENCY_KEY.test(idempotencyKey)) invalid();
  const messageId = optionalString(body.message_id, 36, 36);
  if (messageId !== null && !UUID.test(messageId)) invalid();

  const channel = body.channel;
  const category = body.category;
  if (channel !== "WHATSAPP" && channel !== "EMAIL") invalid();
  if (category !== "TRANSACTIONAL" && category !== "COLLECTION" && category !== "ACCESS_CODE") {
    invalid();
  }
  const to = optionalString(body.to, 3, 320);
  if (!to) invalid();

  const text = optionalString(body.text, 1, 4000);
  const subject = optionalString(body.subject, 1, 200);
  const html = optionalString(body.html, 1, 12_000);
  let accessCode: MessageRequest["accessCode"] = null;
  if (body.access_code !== undefined) {
    const raw = body.access_code;
    if (!raw || typeof raw !== "object" || Array.isArray(raw)) invalid();
    const record = raw as Record<string, unknown>;
    if (Object.keys(record).some((key) => key !== "code" && key !== "expires_in_minutes")) {
      invalid();
    }
    if (typeof record.code !== "string" || !/^\d{4,8}$/.test(record.code)) invalid();
    const minutes = record.expires_in_minutes;
    if (typeof minutes !== "number" || !Number.isInteger(minutes) || minutes < 1 || minutes > 60) {
      invalid();
    }
    accessCode = { code: record.code, expiresInMinutes: minutes };
  }

  if (category === "ACCESS_CODE") {
    // A EVA monta o texto do código: quem chama nunca manda texto livre junto.
    if (!accessCode || text !== null || html !== null || subject !== null) invalid();
  } else {
    if (accessCode || text === null) invalid();
    if (channel === "EMAIL" && subject === null) invalid();
  }
  if (channel === "WHATSAPP" && (subject !== null || html !== null)) invalid();

  return {
    tenantSlug,
    organizationId: organizationId.toLowerCase(),
    messageId: messageId?.toLowerCase() ?? null,
    idempotencyKey,
    channel,
    category,
    to,
    text,
    subject,
    html,
    accessCode,
    traceId: optionalString(body.trace_id, 8, 128),
  };
}

export function canonicalDestination(channel: Channel, to: string): string | null {
  if (channel === "WHATSAPP") return canonicalBrazilianWhatsAppPhone(to);
  const email = to.trim().toLowerCase();
  return email.length <= 320 && EMAIL.test(email) ? email : null;
}

export function escapeHtml(value: string): string {
  return value
    .replace(/&/g, "&amp;")
    .replace(/</g, "&lt;")
    .replace(/>/g, "&gt;")
    .replace(/"/g, "&quot;")
    .replace(/'/g, "&#39;");
}

export function formatSender(displayName: string, email: string): string {
  const safeName =
    displayName
      .replace(/[\r\n<>"]/g, " ")
      .replace(/\s+/g, " ")
      .trim() || "EVA";
  return `"${safeName}" <${email}>`;
}

/** Texto fixo do código de acesso; o código nunca é gravado nem registrado em log. */
export function renderAccessCode(
  displayName: string,
  code: string,
  minutes: number,
): { subject: string; text: string } {
  return {
    subject: `Seu código de acesso - ${displayName}`,
    text:
      `${displayName}: seu código de acesso é ${code}. ` +
      `Ele vale por ${minutes} ${minutes === 1 ? "minuto" : "minutos"}. ` +
      "Não compartilhe este código com ninguém.",
  };
}

/**
 * Impressão do conteúdo. O código de acesso entra só como HMAC com chave do
 * servidor (um hash simples de 4 a 8 dígitos seria quebrável), então um código
 * novo com uma chave de idempotência antiga é conflito explícito, não duplicata
 * silenciosa. No PR 575 a chave era o segredo HMAC da integração; aqui é a
 * chave de servidor que quem chama passa (fingerprintKey).
 */
export async function contentFingerprint(
  message: MessageRequest,
  fingerprintKey: string,
): Promise<string> {
  const accessCode = message.accessCode
    ? `ACCESS_CODE:${message.accessCode.expiresInMinutes}:${await hmacSha256Hex(
        fingerprintKey,
        `sg-message-access-code\n${message.idempotencyKey}\n${message.accessCode.code}`,
      )}`
    : null;
  return sha256Hex(
    JSON.stringify([
      message.channel,
      message.category,
      message.subject ?? "",
      accessCode ?? message.text ?? "",
      message.html ?? "",
    ]),
  );
}

export type MessageReply = {
  status: number;
  body: Record<string, unknown>;
};

function reply(
  status: number,
  ok: boolean,
  fields: Record<string, unknown> & { retryable: boolean },
): MessageReply {
  return { status, body: { ok, ...fields } };
}

function refuse(status: number, code: string, message: string, retryable: boolean): MessageReply {
  return reply(status, false, { code, message, retryable });
}

function asRecord(value: unknown): Record<string, unknown> | null {
  return value && typeof value === "object" && !Array.isArray(value)
    ? (value as Record<string, unknown>)
    : null;
}

const SENDER_REASONS: Record<string, string> = {
  channel_disabled: "Este canal não está habilitado para a empresa.",
  whatsapp_sender_missing: "A empresa não tem um WhatsApp remetente configurado na EVA.",
  whatsapp_device_not_assigned: "O WhatsApp remetente não está vinculado a esta empresa na EVA.",
  email_sender_missing: "A empresa não tem um e-mail remetente configurado na EVA.",
  external_effect_disabled: "Os envios externos deste canal estão desligados na EVA.",
};

class StoreUnavailable extends Error {}

async function rpcRecord(
  db: MessagesDb,
  name: string,
  args: Record<string, unknown>,
): Promise<Record<string, unknown> | null> {
  const { data, error } = await db.rpc(name, args);
  if (error) throw new StoreUnavailable(name);
  return asRecord(data);
}

async function process(
  deps: MessagesDependencies,
  message: MessageRequest,
  requestId: string,
  fingerprintKey: string,
): Promise<MessageReply> {
  const log = deps.log ?? (() => undefined);
  const context = {
    requestId,
    tenantSlug: message.tenantSlug,
    organizationId: message.organizationId,
    channel: message.channel,
    category: message.category,
  };

  if (deps.getEnv(MESSAGES_OUTBOUND_ENV)?.trim() !== "true") {
    log("sg_message_refused", { ...context, code: "outbound_disabled" });
    return refuse(
      503,
      "outbound_disabled",
      "Os envios do Super Gestor estão desligados na EVA.",
      true,
    );
  }

  const destination = canonicalDestination(message.channel, message.to);
  if (!destination) {
    return refuse(400, "invalid_destination", "Destino inválido para este canal.", false);
  }

  const sender = await rpcRecord(deps.db, "sg_resolve_message_sender", {
    p_tenant_slug: message.tenantSlug,
    p_organization_id: message.organizationId,
    p_channel: message.channel,
  });
  if (!sender || typeof sender.link_id !== "string") {
    log("sg_message_refused", { ...context, code: "partner_not_linked" });
    return refuse(
      403,
      "partner_not_linked",
      "Esta empresa não está habilitada para enviar mensagens pela EVA.",
      false,
    );
  }
  if (sender.configured !== true) {
    const reason = typeof sender.reason === "string" ? sender.reason : "sender_not_configured";
    log("sg_message_refused", { ...context, code: "sender_not_configured", reason });
    return reply(409, false, {
      code: "sender_not_configured",
      reason,
      message: SENDER_REASONS[reason] ?? "O remetente desta empresa não está configurado na EVA.",
      retryable: false,
    });
  }
  const linkId = sender.link_id;
  const displayName = typeof sender.display_name === "string" ? sender.display_name : "";

  if (message.channel === "WHATSAPP" && sender.device_status !== "connected") {
    log("sg_message_refused", { ...context, code: "whatsapp_device_disconnected" });
    return refuse(
      503,
      "whatsapp_device_disconnected",
      "O WhatsApp remetente da empresa está desconectado na EVA.",
      true,
    );
  }
  if (message.channel === "EMAIL" && !deps.getEnv("RESEND_API_KEY")?.trim()) {
    return refuse(
      503,
      "email_provider_unconfigured",
      "O provedor de e-mail da EVA não está configurado.",
      true,
    );
  }

  const begin = await rpcRecord(deps.db, "sg_begin_message_delivery", {
    p_link_id: linkId,
    p_tenant_slug: message.tenantSlug,
    p_organization_id: message.organizationId,
    p_external_message_id: message.messageId,
    p_idempotency_key: message.idempotencyKey,
    p_channel: message.channel,
    p_category: message.category,
    p_destination: destination,
    p_content_fingerprint: await contentFingerprint(message, fingerprintKey),
  });
  const deliveryId = typeof begin?.delivery_id === "string" ? begin.delivery_id : null;
  const outcome = typeof begin?.outcome === "string" ? begin.outcome : null;
  if (!deliveryId || !outcome) throw new StoreUnavailable("sg_begin_message_delivery");

  switch (outcome) {
    case "DUPLICATE_SENT":
      return reply(200, true, {
        status: "SENT",
        duplicate: true,
        deliveryId,
        provider: begin?.provider ?? null,
        messageId: begin?.provider_message_id ?? null,
        retryable: false,
      });
    case "SUPPRESSED":
      log("sg_message_refused", { ...context, code: "recipient_opted_out" });
      return reply(422, false, {
        status: "SUPPRESSED",
        code: "recipient_opted_out",
        message: "O destinatário pediu para não receber mensagens. Nada foi enviado.",
        deliveryId,
        retryable: false,
      });
    case "DESTINATION_NOT_ALLOWED":
      log("sg_message_refused", { ...context, code: "whatsapp_destination_not_allowed" });
      return reply(403, false, {
        status: "REJECTED",
        code: "whatsapp_destination_not_allowed",
        message:
          "O WhatsApp da EVA ainda não está liberado para este número. " +
          "Na fase de testes, o dono da EVA precisa autorizar o destino. Nada foi enviado.",
        deliveryId,
        retryable: false,
      });
    case "CONFLICT":
      return refuse(
        409,
        "idempotency_conflict",
        "Esta chave já foi usada com outro destino ou conteúdo (um código novo exige chave nova).",
        false,
      );
    case "IN_FLIGHT":
      return refuse(409, "delivery_in_progress", "Este envio já está em andamento.", true);
    case "DELIVERY_UNKNOWN":
      return reply(502, false, {
        status: "DELIVERY_UNKNOWN",
        code: "delivery_unknown",
        message: "Um envio anterior pode ter saído. Para evitar duplicidade, não será repetido.",
        deliveryId,
        retryable: false,
      });
    case "NEW":
    case "RETRY":
      break;
    default:
      return refuse(409, "delivery_not_retryable", "Este envio não pode mais ser repetido.", false);
  }

  const accessCode = message.accessCode
    ? renderAccessCode(displayName, message.accessCode.code, message.accessCode.expiresInMinutes)
    : null;
  const text = accessCode?.text ?? message.text ?? "";
  const provider =
    message.channel === "EMAIL"
      ? "RESEND"
      : String(sender.device_provider ?? "").toLowerCase() === "uazapi"
        ? "UAZAPI"
        : "EVOLUTION";

  let providerMessageId: string;
  try {
    if (message.channel === "WHATSAPP") {
      ({ messageId: providerMessageId } = await deps.sendWhatsApp({
        deviceId: String(sender.device_id),
        deviceProvider: String(sender.device_provider ?? ""),
        instanceName: String(sender.device_instance_name ?? ""),
        to: destination,
        text,
      }));
    } else {
      ({ messageId: providerMessageId } = await deps.sendEmail({
        from: formatSender(displayName, String(sender.email_from_address)),
        replyTo: typeof sender.email_reply_to === "string" ? sender.email_reply_to : null,
        to: destination,
        subject: accessCode?.subject ?? message.subject ?? "",
        html: message.html ?? `<p>${escapeHtml(text).replace(/\r?\n/g, "<br>")}</p>`,
        text,
        // Fixo por linha de envio: o provedor deduplica as novas tentativas.
        idempotencyKey: `sg-message/${deliveryId}`,
        tags: [
          { name: "source", value: "super_gestor" },
          { name: "category", value: message.category.toLowerCase() },
        ],
      }));
    }
    if (!providerMessageId) throw new DeliveryFailure("unknown", "provider_unconfirmed");
  } catch (error) {
    const failure =
      error instanceof DeliveryFailure ? error : new DeliveryFailure("unknown", "provider_error");
    // O e-mail leva chave de idempotência do provedor, então uma tentativa sem
    // confirmação pode ser repetida enquanto o Resend ainda deduplica (o banco
    // para de repetir e-mail incerto depois de 23 horas); WhatsApp nunca é reenviado.
    const status =
      failure.outcome === "rejected"
        ? "REJECTED"
        : failure.outcome === "retryable" || message.channel === "EMAIL"
          ? "FAILED"
          : "DELIVERY_UNKNOWN";
    const code = /^[a-z0-9_.-]{1,100}$/.test(failure.code) ? failure.code : "provider_error";
    const finishArgs = {
      p_delivery_id: deliveryId,
      p_status: status,
      p_provider: provider,
      p_provider_message_id: null,
      p_error_code: code,
      p_outcome_uncertain: failure.outcome === "unknown",
    };
    // Uma tentativa extra: falha não gravada deixa a linha em SENDING, e uma
    // linha de WhatsApp parada em SENDING nunca é reenviada.
    let { error: finishError } = await deps.db.rpc("sg_finish_message_delivery", finishArgs);
    if (finishError) {
      ({ error: finishError } = await deps.db.rpc("sg_finish_message_delivery", finishArgs));
    }
    log("sg_message_failed", { ...context, deliveryId, status, code, recorded: !finishError });
    if (finishError && status === "FAILED") {
      return reply(503, false, {
        status,
        code: "messages_store_unavailable",
        message:
          "O provedor não aceitou o envio, e o registro da falha não foi gravado. " +
          "Pode tentar de novo depois de alguns minutos.",
        deliveryId,
        retryable: true,
      });
    }
    return reply(status === "FAILED" ? 503 : status === "REJECTED" ? 422 : 502, false, {
      status,
      code,
      message:
        status === "FAILED"
          ? "O provedor não aceitou o envio agora. Pode tentar de novo."
          : status === "REJECTED"
            ? "O provedor recusou a mensagem."
            : "Não foi possível confirmar se a mensagem saiu. Ela não será repetida.",
      deliveryId,
      retryable: status === "FAILED",
    });
  }

  const { data: finished, error: finishError } = await deps.db.rpc("sg_finish_message_delivery", {
    p_delivery_id: deliveryId,
    p_status: "SENT",
    p_provider: provider,
    p_provider_message_id: providerMessageId,
    p_error_code: null,
    p_outcome_uncertain: false,
  });
  if (finishError || finished !== true) {
    // O provedor aceitou a mensagem: nunca convidar a reenviar.
    log("sg_message_sent_unrecorded", { ...context, deliveryId });
    return reply(502, false, {
      status: "DELIVERY_UNKNOWN",
      code: "delivery_confirmation_unrecorded",
      message: "A mensagem saiu, mas o registro não foi concluído. Ela não será repetida.",
      deliveryId,
      provider,
      messageId: providerMessageId,
      retryable: false,
    });
  }
  log("sg_message_sent", { ...context, deliveryId, provider });
  return reply(200, true, {
    status: "SENT",
    duplicate: false,
    deliveryId,
    provider,
    messageId: providerMessageId,
    retryable: false,
  });
}

/**
 * Entrega uma mensagem já validada. Nunca lança: falha do banco ou interna vira
 * resposta 503/500 repetível, como no receptor do PR 575.
 */
export async function deliverMessage(
  deps: MessagesDependencies,
  message: MessageRequest,
  fingerprintKey: string,
): Promise<MessageReply> {
  const requestId = crypto.randomUUID();
  const log = deps.log ?? (() => undefined);
  let result: MessageReply;
  try {
    result = await process(deps, message, requestId, fingerprintKey);
  } catch (error) {
    if (error instanceof StoreUnavailable) {
      log("sg_message_error", { requestId, code: "messages_store_unavailable" });
      result = refuse(
        503,
        "messages_store_unavailable",
        "O registro de mensagens está indisponível.",
        true,
      );
    } else {
      log("sg_message_error", { requestId, code: "internal_error" });
      result = refuse(500, "internal_error", "Erro interno ao processar a mensagem.", true);
    }
  }
  return { status: result.status, body: { ...result.body, requestId } };
}
