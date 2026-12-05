// Pedaços puros do robô WhatsApp do MobiPedidos (Trem 1): textos do contrato, telefone e opt-out.
// Sem import remoto: é carregado pelos testes unitários e pelas edges pedidos-whatsapp*.

export type NotifyKind =
  | "received"
  | "on_the_way"
  | "ready_for_pickup"
  | "done"
  | "cancelled"
  | "courier_tracking";

export const WA_FOOTER_OPT_OUT = "Para não receber avisos, responda SAIR.";
export const WA_OPT_OUT_CONFIRMATION =
  "Pronto! Você não vai mais receber avisos de pedidos por aqui.";
export const WA_MENU_REPLY_WINDOW_SECONDS = 12 * 60 * 60;

export type NotifyTextInput = {
  kind: string;
  firstName?: string | null;
  orderNumber: string | number;
  storeName: string;
  trackingUrl?: string | null;
  /** Rastreio do entregador FreeMobi (só https). */
  courierTrackingUrl?: string | null;
  etaMinutes?: number | null;
};

/** Só https, sem credencial, sem espaço; mesma regra do banco e do safeTrackingUrl do front. */
export function safeCourierTrackingUrl(raw: unknown): string | null {
  if (typeof raw !== "string" || raw.length > 500) return null;
  if (!/^https:\/\/[A-Za-z0-9][A-Za-z0-9.-]*(:[0-9]{1,5})?([/?#][^\s\p{Cc}]*)?$/u.test(raw))
    return null;
  return raw;
}

function courierLines(input: NotifyTextInput): string {
  const url = safeCourierTrackingUrl(input.courierTrackingUrl);
  if (!url) return "";
  const eta = Number(input.etaMinutes);
  const etaLine =
    Number.isInteger(eta) && eta >= 1 && eta <= 600 ? `\nPrevisão de chegada: ${eta} min.` : "";
  return `\nAcompanhe o entregador em tempo real: ${url}${etaLine}`;
}

/** Só o primeiro nome entra na mensagem. */
export function firstNameOf(full: unknown): string {
  if (typeof full !== "string") return "";
  const first = full.trim().split(/\s+/)[0] ?? "";
  return first.slice(0, 40);
}

/** Textos pt-BR do contrato. Devolve null para tipo desconhecido. */
export function buildNotifyText(input: NotifyTextInput): string | null {
  const n = String(input.orderNumber);
  const store = input.storeName;
  const link = input.trackingUrl ?? "";
  switch (input.kind) {
    case "received": {
      const name = firstNameOf(input.firstName);
      const head = name ? `Oi, ${name}!` : "Oi!";
      return `${head} Recebemos seu pedido #${n} na ${store}. Acompanhe aqui: ${link}\n\n${WA_FOOTER_OPT_OUT}`;
    }
    case "on_the_way":
      return `Seu pedido #${n} saiu para entrega! ${link}`.trim() + courierLines(input);
    case "courier_tracking": {
      const lines = courierLines(input);
      return lines ? `Seu pedido #${n} está a caminho.${lines}` : null;
    }
    case "ready_for_pickup":
      return `Seu pedido #${n} está pronto para retirada na ${store}.`;
    case "done":
      return `Pedido #${n} entregue. Obrigado pela preferência! 😊`;
    case "cancelled":
      return `Seu pedido #${n} foi cancelado. Dúvidas? Responda esta mensagem.`;
    default:
      return null;
  }
}

export function menuReplyText(storeMenuUrl: string): string {
  return `Olá! Faça seu pedido pelo nosso cardápio: ${storeMenuUrl}`;
}

/** SAIR/PARAR, sem acento, sem diferença de caixa, tolerando pontuação final. */
export function isOptOutText(raw: unknown): boolean {
  if (typeof raw !== "string") return false;
  const text = raw.normalize("NFD").replace(/[̀-ͯ]/g, "").trim().toLowerCase();
  return /^(sair|parar)[\s.!]*$/.test(text);
}

/** E.164 do contrato (`^\+[1-9][0-9]{7,14}$`); 10 ou 11 dígitos ganham +55. */
export function toE164(raw: unknown): string | null {
  let digits = String(raw ?? "")
    .replace(/@.*$/, "")
    .replace(/\D/g, "");
  if (digits.length === 10 || digits.length === 11) digits = `55${digits}`;
  const e164 = `+${digits}`;
  return /^\+[1-9][0-9]{7,14}$/.test(e164) ? e164 : null;
}

/** Mascara o número para a tela: só os 4 últimos dígitos aparecem. */
export function maskPhone(raw: unknown): string | null {
  const digits = String(raw ?? "").replace(/\D/g, "");
  if (digits.length < 8) return null;
  return `${"*".repeat(digits.length - 4)}${digits.slice(-4)}`;
}

/** Erro curto e sem PII para `last_error`: só um código estável, nunca texto do provedor. */
export function safeErrorCode(error: unknown): string {
  const candidate =
    error && typeof error === "object"
      ? ((error as { code?: unknown }).code ?? (error as { status?: unknown }).status)
      : null;
  if (typeof candidate === "string" && /^[a-z0-9_]{1,60}$/i.test(candidate)) {
    return `MP-WA-502-${candidate.toUpperCase()}`;
  }
  if (typeof candidate === "number" && Number.isInteger(candidate)) {
    return `MP-WA-502-HTTP_${candidate}`;
  }
  return "MP-WA-500-SEND";
}
