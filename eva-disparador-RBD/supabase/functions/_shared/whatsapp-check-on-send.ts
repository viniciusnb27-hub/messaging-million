// Checagem de WhatsApp no momento do envio (campanha por segmento, adendo 09/11).
// Uma consulta UAZAPI `POST {baseUrl}/chat/check` por envio, com o chip que vai disparar.
// Nunca lança: devolve ok | missing | error.

export type WhatsAppCheckResult = "ok" | "missing" | "error";

export type WhatsAppCheckDevice = {
  provider?: string | null;
  api_url?: string | null;
  instance_token?: string | null;
};

export const WHATSAPP_CHECK_TIMEOUT_MS = 8_000;

/** Contato precisa de consulta antes do envio? Só `pending` e `error`; `ok`/`missing`/null não. */
export function shouldCheckWhatsAppOnSend(check: string | null | undefined): boolean {
  return check === "pending" || check === "error";
}

/** Resultado da checagem -> o que fazer com o contato. */
export type WhatsAppCheckDecision = "send" | "skip_missing" | "retry_later";

export function whatsAppCheckDecision(result: WhatsAppCheckResult): WhatsAppCheckDecision {
  if (result === "ok") return "send";
  if (result === "missing") return "skip_missing";
  return "retry_later";
}

function checkBaseUrl(apiUrl: string): string {
  let value = apiUrl.trim().replace(/\/+$/, "");
  if (!/^https?:\/\//i.test(value)) value = `https://${value}`;
  return value;
}

/** Mesmo formato de `parseCheckResponse` do Cofre: casa pelo campo `query`. */
export function parseWhatsAppCheckBody(phone: string, body: unknown): WhatsAppCheckResult {
  const digits = phone.replace(/\D/g, "");
  const items = Array.isArray(body)
    ? body
    : body && typeof body === "object" && Array.isArray((body as { data?: unknown }).data)
      ? (body as { data: unknown[] }).data
      : [];
  for (const raw of items) {
    if (!raw || typeof raw !== "object") continue;
    const item = raw as { query?: unknown; error?: unknown; isInWhatsapp?: unknown };
    if (String(item.query ?? "").replace(/\D/g, "") !== digits) continue;
    if (item.error || typeof item.isInWhatsapp !== "boolean") return "error";
    return item.isInWhatsapp ? "ok" : "missing";
  }
  return "error";
}

export async function checkWhatsAppOnSend(
  device: WhatsAppCheckDevice,
  phone: string,
  options: { fetchImpl?: typeof fetch; timeoutMs?: number } = {},
): Promise<WhatsAppCheckResult> {
  // Só a UAZAPI tem /chat/check. Outro provedor não consulta, então nunca confirma o número:
  // devolve "error" (o contato fica para depois), jamais "ok" sem consulta.
  if (device.provider !== "uazapi") return "error";
  if (!device.api_url || !device.instance_token) return "error";
  const fetchImpl = options.fetchImpl ?? fetch;
  const controller = new AbortController();
  const timer = setTimeout(
    () => controller.abort(),
    options.timeoutMs ?? WHATSAPP_CHECK_TIMEOUT_MS,
  );
  try {
    const response = await fetchImpl(`${checkBaseUrl(device.api_url)}/chat/check`, {
      method: "POST",
      redirect: "error",
      headers: { token: device.instance_token, "content-type": "application/json" },
      body: JSON.stringify({ numbers: [phone] }),
      signal: controller.signal,
    });
    if (!response.ok) return "error";
    const text = await response.text().catch(() => "");
    let body: unknown;
    try {
      body = JSON.parse(text);
    } catch {
      return "error";
    }
    return parseWhatsAppCheckBody(phone, body);
  } catch {
    return "error";
  } finally {
    clearTimeout(timer);
  }
}
