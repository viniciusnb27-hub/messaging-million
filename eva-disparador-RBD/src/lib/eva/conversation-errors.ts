/**
 * Plain Portuguese messages for the seller when sending a WhatsApp reply or taking over /
 * returning a conversation fails. Raw texts such as "Edge Function returned a non-2xx
 * status code" or "Conversation is not authorized for this actor" never reach the screen.
 */

type FunctionsErrorLike = { message?: string; context?: unknown } | null | undefined;
type RpcErrorLike = { message?: string; code?: string } | null | undefined;

const SEND_FALLBACK = "Não foi possível enviar a mensagem. Tente de novo em instantes.";

const SEND_BY_STATUS: Record<number, string> = {
  400: "Escreva a mensagem antes de enviar.",
  401: "Sua sessão expirou. Entre de novo na Eva.",
  403: "Você ainda não pode responder esta conversa. Clique em “Assumir atendimento” e tente de novo.",
  404: "Conversa ou aparelho de WhatsApp não encontrado. Atualize a página.",
  409: "Esta mensagem já está sendo enviada. Aguarde alguns segundos.",
  423: "O envio pelo WhatsApp está desligado no momento. Fale com o gestor.",
  429: "Muitas mensagens seguidas. Aguarde um minuto e tente de novo.",
};

export function looksPortuguese(text: string) {
  return /[ãõçáéíóúâêô]|\b(não|você|mensagem|conversa|atendimento)\b/i.test(text);
}

/** Reads the HTTP status and the API `error` text of a supabase.functions.invoke error. */
async function readFunctionError(error: FunctionsErrorLike) {
  const context = error && typeof error === "object" ? error.context : null;
  if (!(context instanceof Response)) return { status: null as number | null, apiMessage: null };
  let apiMessage: string | null = null;
  try {
    const payload = await context.clone().json();
    const raw = typeof payload?.error === "string" ? payload.error : payload?.error?.message;
    if (typeof raw === "string" && raw.trim()) apiMessage = raw.trim();
  } catch {
    // No JSON body: the status alone decides the message.
  }
  return { status: context.status, apiMessage };
}

export async function describeSendMessageError(error: FunctionsErrorLike): Promise<string> {
  const { status, apiMessage } = await readFunctionError(error);
  // The server already answers some refusals in Portuguese; those are shown as they are.
  if (apiMessage && looksPortuguese(apiMessage) && status !== 500) return apiMessage;
  if (status !== null && SEND_BY_STATUS[status]) return SEND_BY_STATUS[status];
  return SEND_FALLBACK;
}

export function describeConversationControlError(
  error: RpcErrorLike,
  action: "takeover" | "return",
): string {
  const message = error?.message ?? "";
  if (/current human owner/i.test(message)) {
    return "Só quem assumiu o atendimento pode devolver a conversa para a EVA.";
  }
  if (/not under human control/i.test(message)) {
    return "Esta conversa já está com a EVA.";
  }
  if (/evidence|required/i.test(message) && action === "return") {
    return "Para devolver para a EVA, preencha resumo, resultado e próxima ação.";
  }
  if (error?.code === "42501" || /not authorized|permission denied/i.test(message)) {
    return action === "takeover"
      ? "Você não tem acesso a esta conversa. Peça ao gestor para liberar o aparelho."
      : "Você não tem acesso a esta conversa.";
  }
  return action === "takeover"
    ? "Não foi possível assumir o atendimento. Tente de novo."
    : "Não foi possível devolver a conversa para a EVA. Tente de novo.";
}

/** Generic RPC failure text: keeps a Portuguese server message, hides English/technical ones. */
export function describeRpcError(error: RpcErrorLike, fallback: string): string {
  const message = error?.message?.trim() ?? "";
  if (message && looksPortuguese(message)) return message;
  return fallback;
}

/**
 * Texto de erro seguro para a tela, a partir de qualquer coisa lançada (Error, erro do
 * Supabase ou texto). Mantém a mensagem só se já estiver em português; mensagem em inglês
 * ou código técnico (ex.: "Failed to fetch", "eva_rpc_failed:nome") vira o texto `fallback`.
 */
export function describeError(error: unknown, fallback: string): string {
  const message =
    typeof error === "string"
      ? error
      : error && typeof error === "object" && "message" in error
        ? (error as { message?: unknown }).message
        : "";
  return typeof message === "string" && message.trim() && looksPortuguese(message)
    ? message.trim()
    : fallback;
}
