// Adaptador do Messaging Million: fila de envio do WhatsApp oficial (contas BM da Meta).
//
// A Eva nunca fala com a Meta para o disparo oficial e nunca guarda o token da BM: entrega o
// contato ao Messaging Million (POST /v1/messages), que respeita a velocidade de cada número e o
// teto diário de cada BM. Segredos: MESSAGING_MILLION_URL e MESSAGING_MILLION_API_KEY.
//
// O POST é idempotente: a mesma campanha, o mesmo destinatário e o mesmo conteúdo devolvem o
// mesmo id. Por isso repetir depois de uma falha de rede é seguro (no mesmo dia: o prazo de
// validade faz parte do conteúdo).
import { z } from "https://esm.sh/zod@4.4.3";

export type MessagingMillionConfig = {
  baseUrl: string;
  apiKey: string;
  timeoutMs?: number;
  fetchImpl?: typeof fetch;
};

export type MessagingMillionTemplate = {
  name: string;
  language: { code: string };
  components?: Array<Record<string, unknown>>;
};

export type EnqueueInput = {
  campaignId: string;
  senderId: string;
  template: MessagingMillionTemplate;
  expiresAt: string;
  recipients: Array<{ phone: string; consentReference: string }>;
};

export type EnqueueOutcome =
  | { kind: "queued"; messageIds: string[] }
  /** Pedido recusado (dado inválido, conflito de conteúdo): repetir igual não adianta. */
  | { kind: "rejected"; status: number; code: string }
  /** Número não cadastrado no Messaging Million ou BM sem token: pausar a campanha. */
  | { kind: "sender_not_ready"; status: number }
  /** Chave errada: pausar a campanha até corrigir o segredo. */
  | { kind: "unauthorized" }
  /** Rede, tempo esgotado ou erro 5xx: tentar de novo mais tarde (é idempotente). */
  | { kind: "unavailable"; status: number | null };

export type MessageStatus = {
  id: string;
  status: string;
  lastErrorCode: string | null;
};

const enqueueResponse = z.object({ messageIds: z.array(z.string().uuid()).min(1) }).passthrough();
const lookupResponse = z
  .object({
    messages: z.array(
      z
        .object({
          id: z.string().uuid(),
          status: z.string(),
          lastErrorCode: z.string().nullable().optional(),
        })
        .passthrough(),
    ),
  })
  .passthrough();

export function messagingMillionConfigFromEnv(
  read: (name: string) => string | undefined,
): MessagingMillionConfig | null {
  const baseUrl = read("MESSAGING_MILLION_URL")?.trim();
  const apiKey = read("MESSAGING_MILLION_API_KEY")?.trim();
  if (!baseUrl || !apiKey) return null;
  const url = new URL(baseUrl);
  if (url.protocol !== "https:" && !["localhost", "127.0.0.1"].includes(url.hostname)) {
    throw new Error("MESSAGING_MILLION_URL precisa ser https.");
  }
  return { baseUrl: url.origin, apiKey };
}

async function request(
  config: MessagingMillionConfig,
  path: string,
  init: { method: string; body?: unknown },
): Promise<{ status: number; body: unknown } | null> {
  const fetchImpl = config.fetchImpl ?? fetch;
  try {
    const response = await fetchImpl(`${config.baseUrl}${path}`, {
      method: init.method,
      headers: {
        "X-API-Key": config.apiKey,
        Accept: "application/json",
        ...(init.body === undefined ? {} : { "Content-Type": "application/json" }),
      },
      body: init.body === undefined ? undefined : JSON.stringify(init.body),
      redirect: "error",
      signal: AbortSignal.timeout(config.timeoutMs ?? 10_000),
    });
    const text = await response.text();
    let body: unknown = null;
    try {
      body = text ? JSON.parse(text) : null;
    } catch {
      body = null;
    }
    return { status: response.status, body };
  } catch {
    return null;
  }
}

export async function enqueueOfficialMessages(
  config: MessagingMillionConfig,
  input: EnqueueInput,
): Promise<EnqueueOutcome> {
  const result = await request(config, "/v1/messages", { method: "POST", body: input });
  if (!result) return { kind: "unavailable", status: null };
  if (result.status === 202 || result.status === 200) {
    const parsed = enqueueResponse.safeParse(result.body);
    return parsed.success
      ? { kind: "queued", messageIds: parsed.data.messageIds }
      : { kind: "unavailable", status: result.status };
  }
  if (result.status === 401 || result.status === 403) return { kind: "unauthorized" };
  if (result.status === 422) return { kind: "sender_not_ready", status: result.status };
  if (result.status === 400 || result.status === 409) {
    const code =
      result.body && typeof result.body === "object" && "error" in result.body
        ? String((result.body as { error: unknown }).error).slice(0, 80)
        : `http_${result.status}`;
    return { kind: "rejected", status: result.status, code };
  }
  return { kind: "unavailable", status: result.status };
}

/** Status de até 500 mensagens (para conferir o que o webhook não trouxe). */
export async function lookupOfficialMessages(
  config: MessagingMillionConfig,
  ids: string[],
): Promise<MessageStatus[] | null> {
  if (ids.length === 0) return [];
  const result = await request(config, "/v1/messages/lookup", {
    method: "POST",
    body: { ids: ids.slice(0, 500) },
  });
  if (!result || result.status !== 200) return null;
  const parsed = lookupResponse.safeParse(result.body);
  if (!parsed.success) return null;
  return parsed.data.messages.map((message) => ({
    id: message.id,
    status: message.status,
    lastErrorCode: message.lastErrorCode ?? null,
  }));
}

/** Templates da WABA do número, buscados pelo Messaging Million com o token da BM. */
export async function listSenderTemplates(
  config: MessagingMillionConfig,
  phoneNumberId: string,
): Promise<unknown[] | null> {
  if (!/^[0-9]{5,32}$/.test(phoneNumberId)) return null;
  const result = await request(config, `/v1/meta/senders/${phoneNumberId}/templates`, {
    method: "GET",
  });
  if (!result || result.status !== 200) return null;
  const data = (result.body as { data?: unknown } | null)?.data;
  return Array.isArray(data) ? data : null;
}

/**
 * Repassa o webhook da Meta, byte a byte e com a assinatura original, para o Messaging Million
 * atualizar a fila dele. O chamador deve devolver erro transitório à Meta se o repasse falhar,
 * pois uma consulta posterior ao MM não recupera um recibo que o MM nunca recebeu.
 */
export async function forwardMetaWebhook(
  config: MessagingMillionConfig,
  rawBody: string,
  signature: string,
): Promise<boolean> {
  const fetchImpl = config.fetchImpl ?? fetch;
  try {
    const response = await fetchImpl(`${config.baseUrl}/webhooks/whatsapp`, {
      method: "POST",
      headers: { "Content-Type": "application/json", "X-Hub-Signature-256": signature },
      body: rawBody,
      redirect: "error",
      signal: AbortSignal.timeout(config.timeoutMs ?? 5_000),
    });
    await response.body?.cancel();
    return response.ok;
  } catch {
    return false;
  }
}

/** Estado do Messaging Million para o status oficial do contato na Eva. */
export function officialStatusFromMessagingMillion(status: string): string | null {
  switch (status.toUpperCase()) {
    case "PENDING":
    case "RETRY":
    case "SUBMITTING":
      return "queued";
    case "ACCEPTED":
      return "accepted";
    case "SENT":
      return "sent";
    case "DELIVERED":
      return "delivered";
    case "READ":
      return "read";
    case "FAILED":
      return "failed";
    case "EXPIRED":
      return "expired";
    case "UNKNOWN":
      return "unknown";
    default:
      return null;
  }
}
