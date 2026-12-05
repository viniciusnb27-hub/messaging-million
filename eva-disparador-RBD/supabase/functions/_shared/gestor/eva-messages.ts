// Mensagens do GestorFlow pela EVA (WhatsApp e e-mail), no mesmo projeto.
// Contrato do pedido: C:/Users/user/ec/tools/super-gestor-eva-bridge.md (seção 3).
//
// No projeto da EVA o GestorFlow está no mesmo banco: em vez do POST assinado
// (HMAC + nonce) no receptor super-gestor-messages, o envio roda aqui, no
// próprio worker, pelo núcleo portado do PR 575 (eva-messages-core.ts), que
// chama com o service_role as RPCs public.sg_* e usa os helpers da EVA: o
// WhatsApp do próprio aparelho da empresa (UAZAPI/Evolution, com a prontidão do
// aparelho) e o e-mail pelo Resend.
//
// Modo (GESTOR_EVA_MESSAGES_MODE, padrão off):
// - internal: envia pela EVA, respeitando SG_MESSAGES_OUTBOUND_ENABLED, opt-out
//   e a liberação global do WhatsApp da EVA, como o PR 575;
// - fake: nada sai; quem chama grava o status próprio SIMULATED (nunca "entregue");
// - off (ou vazio): nada sai.
// Nunca envia fora do modo internal. Em internal sem GESTOR_DATA_ENCRYPTION_KEY
// (chave da impressão do código de acesso), nada sai.
import {
  getDeviceCredentials,
  HttpError,
  createServiceClient,
  logEvent,
} from "../request-security.ts";
import { ProviderError, sendText } from "../whatsappProvider.ts";
import { EmailProviderError, sendResendEmail } from "../email-delivery.ts";
import {
  evaluateSalvyDeviceDispatchReadiness,
  type SalvyReadinessClient,
} from "../salvyDispatchReadiness.ts";
import {
  DeliveryFailure,
  deliverMessage,
  InvalidMessageRequest,
  type MessagesDb,
  type MessagesDependencies,
  parseMessageRequest,
} from "./eva-messages-core.ts";
import { serviceClient } from "./supabase.ts";

const BODY_LIMIT_BYTES = 16 * 1024;
const IDEMPOTENCY_KEY = /^[A-Za-z0-9:._-]{8,200}$/;
const SLUG = /^[a-z0-9]+(?:-[a-z0-9]+)*$/;
const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;

export type EvaChannel = "WHATSAPP" | "EMAIL";
export type EvaCategory = "TRANSACTIONAL" | "COLLECTION" | "ACCESS_CODE";

export type EvaMessagesConfig =
  | { mode: "internal"; fingerprintKey: string }
  | { mode: "fake" }
  | { mode: "off" }
  | { mode: "unconfigured"; reason: string };

/** Falha que não melhora com nova tentativa (payload inválido, configuração). */
export class EvaMessageError extends Error {
  readonly retryable: boolean;
  constructor(message: string, retryable: boolean) {
    super(message);
    this.name = "EvaMessageError";
    this.retryable = retryable;
  }
}

export function resolveEvaMessagesConfig(
  getEnv: (name: string) => string | undefined,
): EvaMessagesConfig {
  const mode = getEnv("GESTOR_EVA_MESSAGES_MODE")?.trim().toLowerCase() || "off";
  if (mode === "off") return { mode: "off" };
  if (mode === "fake") return { mode: "fake" };
  if (mode !== "internal") {
    return { mode: "unconfigured", reason: `GESTOR_EVA_MESSAGES_MODE desconhecido: ${mode}.` };
  }
  const fingerprintKey = (getEnv("GESTOR_DATA_ENCRYPTION_KEY") ?? "").trim();
  if (!fingerprintKey) {
    return { mode: "unconfigured", reason: "GESTOR_DATA_ENCRYPTION_KEY não configurada." };
  }
  return { mode: "internal", fingerprintKey };
}

/** Pedido do contrato, já com as chaves em snake_case. */
export type EvaMessagePayload = Record<string, unknown>;

interface BaseInput {
  tenantSlug: string;
  organizationId: string;
  messageId?: string | null;
  idempotencyKey: string;
  channel: string;
  to: string;
}

function base(input: BaseInput): EvaMessagePayload {
  const channel = String(input.channel).toUpperCase();
  if (channel !== "WHATSAPP" && channel !== "EMAIL") {
    throw new EvaMessageError(`Canal ${input.channel} não sai pela EVA.`, false);
  }
  if (!SLUG.test(input.tenantSlug) || input.tenantSlug.length > 64) {
    throw new EvaMessageError("Empresa sem identificador (tenant) válido.", false);
  }
  if (!UUID.test(input.organizationId)) {
    throw new EvaMessageError("Empresa inválida.", false);
  }
  if (!IDEMPOTENCY_KEY.test(input.idempotencyKey)) {
    throw new EvaMessageError("Chave de idempotência inválida.", false);
  }
  const to = input.to.trim();
  if (to.length < 3 || to.length > 320) {
    throw new EvaMessageError("Destino da mensagem inválido.", false);
  }
  const payload: EvaMessagePayload = {
    tenant_slug: input.tenantSlug,
    organization_id: input.organizationId.toLowerCase(),
    idempotency_key: input.idempotencyKey,
    channel,
    to,
  };
  if (input.messageId && UUID.test(input.messageId)) {
    payload.message_id = input.messageId.toLowerCase();
  }
  return payload;
}

/** WhatsApp ou e-mail com texto pronto (avisos e régua de cobrança). */
export function buildTextMessage(
  input: BaseInput & {
    category: "TRANSACTIONAL" | "COLLECTION";
    text: string;
    subject?: string | null;
    html?: string | null;
  },
): EvaMessagePayload {
  const payload = base(input);
  const text = String(input.text ?? "").trim();
  if (!text) throw new EvaMessageError("Mensagem sem texto.", false);
  if (text.length > 4000) throw new EvaMessageError("Mensagem acima de 4000 caracteres.", false);
  payload.category = input.category;
  payload.text = text;
  if (payload.channel === "EMAIL") {
    const subject = String(input.subject ?? "").trim();
    if (!subject) throw new EvaMessageError("E-mail sem assunto.", false);
    if (subject.length > 200) throw new EvaMessageError("Assunto acima de 200 caracteres.", false);
    payload.subject = subject;
    const html = String(input.html ?? "").trim();
    if (html) {
      if (html.length > 12_000) throw new EvaMessageError("HTML acima do limite.", false);
      payload.html = html;
    }
  }
  return payload;
}

/** Código de acesso: a EVA monta o texto. Sem text, subject nem html. */
export function buildAccessCodeMessage(
  input: BaseInput & { code: string; expiresAt: string; nowMs?: number },
): EvaMessagePayload {
  const payload = base(input);
  if (!/^\d{4,8}$/.test(input.code)) throw new EvaMessageError("Código de acesso inválido.", false);
  const expiresMs = Date.parse(input.expiresAt);
  const remaining = Number.isFinite(expiresMs)
    ? Math.ceil((expiresMs - (input.nowMs ?? Date.now())) / 60_000)
    : 0;
  if (remaining < 1) {
    throw new EvaMessageError("O código expirou antes do envio. Nada foi enviado.", false);
  }
  payload.category = "ACCESS_CODE";
  payload.access_code = { code: input.code, expires_in_minutes: Math.min(60, remaining) };
  return payload;
}

/**
 * Resultado de uma chamada:
 * - SENT: a EVA entregou ao provedor (status "Enviado"; não é confirmação de leitura);
 * - RETRY: nada saiu; tentar de novo com espera crescente (5xx, 429, ou retryable=true);
 * - REJECTED: falha definitiva (4xx); não tentar de novo;
 * - SUPPRESSED: o destinatário pediu para não receber;
 * - UNKNOWN: pode ter saído; nunca repetir sozinho.
 */
export type EvaSendOutcome = {
  kind: "SENT" | "RETRY" | "REJECTED" | "SUPPRESSED" | "UNKNOWN";
  httpStatus: number | null;
  code: string | null;
  message: string;
  messageId: string | null;
  duplicate: boolean;
  deliveryId: string | null;
  requestId: string | null;
};

function text(value: unknown): string | null {
  return typeof value === "string" && value ? value : null;
}

/** Classifica a resposta do núcleo (mesmo status e corpo do receptor do PR 575). */
export function classifyEvaResponse(
  httpStatus: number,
  body: Record<string, unknown> | null,
): EvaSendOutcome {
  const code = text(body?.code);
  const status = text(body?.status);
  const outcome = (kind: EvaSendOutcome["kind"], message: string): EvaSendOutcome => ({
    kind,
    httpStatus,
    code,
    message: text(body?.message) ?? message,
    messageId: text(body?.messageId),
    duplicate: body?.duplicate === true,
    deliveryId: text(body?.deliveryId),
    requestId: text(body?.requestId),
  });

  if (httpStatus >= 200 && httpStatus < 300) {
    if (body?.ok === true && status === "SENT")
      return outcome("SENT", "Mensagem enviada pela EVA.");
    // 2xx fora do contrato: não dá para saber se saiu.
    return outcome("UNKNOWN", "Resposta da EVA fora do contrato.");
  }
  if (
    status === "DELIVERY_UNKNOWN" ||
    code === "delivery_unknown" ||
    code === "delivery_confirmation_unrecorded"
  ) {
    return outcome("UNKNOWN", "A mensagem pode ter saído. Não será repetida.");
  }
  if (status === "SUPPRESSED" || code === "recipient_opted_out") {
    return outcome("SUPPRESSED", "O destinatário pediu para não receber mensagens.");
  }
  // A EVA diz quando repetir (ex.: 503 outbound_disabled, 409 delivery_in_progress).
  if (body?.retryable === true) return outcome("RETRY", `EVA respondeu HTTP ${httpStatus}.`);
  if (body?.retryable === false && httpStatus < 500) {
    return outcome("REJECTED", `EVA recusou (HTTP ${httpStatus}).`);
  }
  if (httpStatus === 408 || httpStatus === 429 || httpStatus >= 500) {
    // A chave de idempotência protege contra envio duplo na nova tentativa.
    return outcome("RETRY", `EVA respondeu HTTP ${httpStatus}.`);
  }
  return outcome("REJECTED", `EVA recusou (HTTP ${httpStatus}).`);
}

function rejected(code: string, message: string): EvaSendOutcome {
  return {
    kind: "REJECTED",
    httpStatus: null,
    code,
    message,
    messageId: null,
    duplicate: false,
    deliveryId: null,
    requestId: null,
  };
}

function whatsappFailure(error: unknown): DeliveryFailure {
  if (error instanceof DeliveryFailure) return error;
  if (error instanceof ProviderError) {
    const code = error.code || "provider_error";
    if (error.outcome === "unknown") return new DeliveryFailure("unknown", code);
    if (["rate_limit", "unavailable", "disconnected"].includes(error.category)) {
      return new DeliveryFailure("retryable", code);
    }
    return new DeliveryFailure("rejected", code);
  }
  // Sem classificação do provedor a mensagem pode ter saído da EVA.
  return new DeliveryFailure("unknown", "provider_error");
}

let realDependencies: MessagesDependencies | null = null;

/**
 * Banco e provedores reais, como o index.ts do receptor do PR 575: as RPCs
 * public.sg_* pelo service_role (schema public) e o envio pelo aparelho da
 * própria empresa ou pelo Resend da EVA.
 */
export function evaMessagesDependencies(): MessagesDependencies {
  if (realDependencies) return realDependencies;
  const evaService = createServiceClient();
  realDependencies = {
    db: serviceClient().schema("public") as unknown as MessagesDb,
    getEnv: (name) => Deno.env.get(name),
    log: logEvent,
    sendWhatsApp: async ({ deviceId, deviceProvider, instanceName, to, text }) => {
      const readiness = await evaluateSalvyDeviceDispatchReadiness(
        evaService as unknown as SalvyReadinessClient,
        deviceId,
      );
      if (!readiness.ready) {
        throw new DeliveryFailure(
          readiness.status === 503 ? "retryable" : "rejected",
          readiness.code,
        );
      }
      let credentials: Awaited<ReturnType<typeof getDeviceCredentials>>;
      try {
        credentials = await getDeviceCredentials(evaService, deviceId);
      } catch (error) {
        // Nada saiu ainda: falha da consulta pode ser repetida; credencial
        // ausente precisa do operador.
        if (error instanceof HttpError && error.code === "credential_lookup_failed") {
          throw new DeliveryFailure("retryable", "whatsapp_device_credentials_unavailable");
        }
        throw new DeliveryFailure("rejected", "whatsapp_device_credentials_missing");
      }
      // Os mesmos campos que sendText precisa antes de qualquer chamada de rede;
      // falta aqui é configuração, não mensagem que pode ter saído.
      const token =
        deviceProvider.toLowerCase() === "uazapi"
          ? credentials.instance_token
          : credentials.api_token;
      if (!credentials.api_url?.trim() || !token?.trim()) {
        throw new DeliveryFailure("rejected", "whatsapp_device_credentials_incomplete");
      }
      try {
        const result = await sendText(
          { provider: deviceProvider, instance_name: instanceName, ...credentials },
          to,
          text,
        );
        return { messageId: String(result.messageId ?? "") };
      } catch (error) {
        throw whatsappFailure(error);
      }
    },
    sendEmail: async (input) => {
      const apiKey = Deno.env.get("RESEND_API_KEY")?.trim();
      if (!apiKey) throw new DeliveryFailure("retryable", "email_provider_unconfigured");
      try {
        const result = await sendResendEmail({ apiKey, ...input });
        return { messageId: String(result.providerMessageId ?? "") };
      } catch (error) {
        if (error instanceof EmailProviderError) {
          throw new DeliveryFailure(
            error.outcome === "rejected" ? "rejected" : "retryable",
            error.code,
          );
        }
        throw new DeliveryFailure("unknown", "provider_error");
      }
    },
  };
  return realDependencies;
}

/** Envia pela EVA no mesmo processo. Nunca lança: falha vira o resultado classificado. */
export async function sendEvaMessage(
  config: Extract<EvaMessagesConfig, { mode: "internal" }>,
  payload: EvaMessagePayload,
  options: { dependencies?: MessagesDependencies } = {},
): Promise<EvaSendOutcome> {
  if (new TextEncoder().encode(JSON.stringify(payload)).byteLength > BODY_LIMIT_BYTES) {
    return rejected("payload_too_large", "Mensagem acima de 16 KB.");
  }
  let message;
  try {
    message = parseMessageRequest(payload);
  } catch (error) {
    if (error instanceof InvalidMessageRequest) {
      return rejected("invalid_payload", "Pedido de mensagem inválido.");
    }
    throw error;
  }
  let dependencies: MessagesDependencies;
  try {
    dependencies = options.dependencies ?? evaMessagesDependencies();
  } catch {
    // Sem SUPABASE_URL/SERVICE_ROLE: nada saiu, tenta de novo depois.
    return { ...rejected("messages_unavailable", "Envio pela EVA indisponível."), kind: "RETRY" };
  }
  const reply = await deliverMessage(dependencies, message, config.fingerprintKey);
  return classifyEvaResponse(reply.status, reply.body);
}

/** Resumo que pode ir para o banco: nunca o destino nem o código. */
export function outcomeRecord(outcome: EvaSendOutcome): Record<string, unknown> {
  return {
    result: outcome.kind,
    httpStatus: outcome.httpStatus,
    code: outcome.code,
    messageId: outcome.messageId,
    duplicate: outcome.duplicate,
    deliveryId: outcome.deliveryId,
    requestId: outcome.requestId,
  };
}
