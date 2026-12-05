// Mensagens do Super Gestor pelo receptor da EVA (super-gestor-messages).
// Contrato: C:/Users/user/ec/tools/super-gestor-eva-bridge.md (seção 3).
//
// Sem imports remotos: o notification-worker e o outbox-worker usam este
// módulo, e o teste roda fora do Deno.
//
// Modo (EVA_MESSAGES_MODE):
// - live: assina e envia para EVA_MESSAGES_ENDPOINT;
// - fake: nada sai; quem chama grava o status próprio SIMULATED (nunca "entregue");
// - off: nada sai; a mensagem fica na fila.
// Sem EVA_MESSAGES_MODE vale o EVA_MODE antigo (fake por padrão). Em live sem
// endereço, segredo ou chave anon, nada sai e a mensagem fica na fila.
import { hmacSha256 } from "./hmac.ts";

export const EVA_MESSAGES_PATH = "/functions/v1/super-gestor-messages";
export const EVA_MESSAGES_SECRET_ENV = "YATTA_SG_MESSAGES_HMAC_SECRET";
const BODY_LIMIT_BYTES = 16 * 1024;
const IDEMPOTENCY_KEY = /^[A-Za-z0-9:._-]{8,200}$/;
const SLUG = /^[a-z0-9]+(?:-[a-z0-9]+)*$/;
const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;

export type EvaChannel = "WHATSAPP" | "EMAIL";
export type EvaCategory = "TRANSACTIONAL" | "COLLECTION" | "ACCESS_CODE";

export type EvaMessagesConfig =
  | { mode: "live"; endpoint: string; secret: string; anonKey: string }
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

function endpointProblem(raw: string): string | null {
  let url: URL;
  try {
    url = new URL(raw);
  } catch {
    return "Endereço da EVA inválido.";
  }
  const isLocal = url.hostname === "localhost" || url.hostname === "127.0.0.1";
  if (url.protocol !== "https:" && !(isLocal && url.protocol === "http:")) {
    return "O endereço da EVA precisa ser https.";
  }
  if (url.username || url.password || url.search || url.hash) {
    return "Endereço da EVA inválido.";
  }
  if (url.pathname !== EVA_MESSAGES_PATH) {
    return `O endereço da EVA precisa terminar em ${EVA_MESSAGES_PATH}.`;
  }
  return null;
}

export function resolveEvaMessagesConfig(
  getEnv: (name: string) => string | undefined,
): EvaMessagesConfig {
  const explicit = getEnv("EVA_MESSAGES_MODE")?.trim().toLowerCase();
  const legacy = getEnv("EVA_MODE")?.trim().toLowerCase();
  const mode = explicit || (legacy && legacy !== "fake" ? "live" : "fake");
  if (mode === "fake") return { mode: "fake" };
  if (mode === "off") return { mode: "off" };
  if (mode !== "live") {
    return { mode: "unconfigured", reason: `EVA_MESSAGES_MODE desconhecido: ${mode}.` };
  }

  const endpoint = (
    getEnv("EVA_MESSAGES_ENDPOINT")?.trim() ||
    getEnv("EVA_WHATSAPP_ENDPOINT") ||
    ""
  ).trim();
  const secret = (getEnv(EVA_MESSAGES_SECRET_ENV) ?? "").trim();
  const anonKey = (getEnv("EVA_SUPABASE_ANON_KEY") ?? "").trim();
  if (!endpoint) return { mode: "unconfigured", reason: "EVA_MESSAGES_ENDPOINT não configurado." };
  const problem = endpointProblem(endpoint);
  if (problem) return { mode: "unconfigured", reason: problem };
  if (new TextEncoder().encode(secret).byteLength < 32) {
    return {
      mode: "unconfigured",
      reason: `${EVA_MESSAGES_SECRET_ENV} ausente ou com menos de 32 bytes.`,
    };
  }
  if (!anonKey) return { mode: "unconfigured", reason: "EVA_SUPABASE_ANON_KEY não configurada." };
  return { mode: "live", endpoint, secret, anonKey };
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

/** Cabeçalhos assinados. Nonce novo a cada chamada. */
export async function signEvaRequest(input: {
  secret: string;
  anonKey: string;
  rawBody: string;
  nowMs?: number;
  nonce?: string;
}): Promise<Record<string, string>> {
  const timestamp = String(Math.floor((input.nowMs ?? Date.now()) / 1000));
  const nonce = input.nonce ?? crypto.randomUUID();
  const canonical = ["POST", EVA_MESSAGES_PATH, timestamp, nonce, input.rawBody].join("\n");
  const signature = await hmacSha256(input.secret.trim(), new TextEncoder().encode(canonical));
  return {
    "content-type": "application/json",
    apikey: input.anonKey,
    authorization: `Bearer ${input.anonKey}`,
    "x-yatta-timestamp": timestamp,
    "x-yatta-nonce": nonce,
    "x-yatta-signature": signature,
  };
}

/**
 * Resultado de uma chamada:
 * - SENT: a EVA entregou ao provedor (status "Enviado"; não é confirmação de leitura);
 * - RETRY: nada saiu; tentar de novo com espera crescente (5xx, 429, rede, ou retryable=true);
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

/** Assina e envia. Nunca lança: falha de rede vira RETRY. */
export async function sendEvaMessage(
  config: { endpoint: string; secret: string; anonKey: string },
  payload: EvaMessagePayload,
  options: { fetchImpl?: typeof fetch; nowMs?: number; timeoutMs?: number } = {},
): Promise<EvaSendOutcome> {
  const rawBody = JSON.stringify(payload);
  if (new TextEncoder().encode(rawBody).byteLength > BODY_LIMIT_BYTES) {
    return {
      kind: "REJECTED",
      httpStatus: null,
      code: "payload_too_large",
      message: "Mensagem acima de 16 KB.",
      messageId: null,
      duplicate: false,
      deliveryId: null,
      requestId: null,
    };
  }
  const headers = await signEvaRequest({
    secret: config.secret,
    anonKey: config.anonKey,
    rawBody,
    nowMs: options.nowMs,
  });
  let response: Response;
  try {
    response = await (options.fetchImpl ?? fetch)(config.endpoint, {
      method: "POST",
      headers,
      body: rawBody,
      signal: AbortSignal.timeout(options.timeoutMs ?? 15_000),
    });
  } catch {
    return {
      kind: "RETRY",
      httpStatus: null,
      code: "network_error",
      message: "Sem resposta da EVA.",
      messageId: null,
      duplicate: false,
      deliveryId: null,
      requestId: null,
    };
  }
  const body = (await response.json().catch(() => null)) as Record<string, unknown> | null;
  return classifyEvaResponse(response.status, body && typeof body === "object" ? body : null);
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
