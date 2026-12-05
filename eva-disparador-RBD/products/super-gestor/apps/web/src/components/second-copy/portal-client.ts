/**
 * Chamada à Edge Function `public-payment-portal` com erros traduzidos para
 * mensagens simples. Não conhece o Supabase: recebe a função `invoke`.
 */

import { gestorFunction } from "../../lib/edge-functions";

/** Nome publicado da função do portal no projeto do EVA. */
export const PUBLIC_PAYMENT_PORTAL_FUNCTION = gestorFunction("public-payment-portal");

export type PortalErrorKind =
  "SESSION_EXPIRED" | "INVALID_CODE" | "BLOCKED" | "NETWORK" | "GENERIC";

export class PortalError extends Error {
  readonly kind: PortalErrorKind;
  constructor(kind: PortalErrorKind, message: string) {
    super(message);
    this.name = "PortalError";
    this.kind = kind;
  }
}

export type PortalInvoke = (
  name: string,
  options: { body: Record<string, unknown> },
) => Promise<{ data: unknown; error: unknown }>;

function hasJsonContext(
  value: unknown,
): value is { context: { status?: number; json: () => Promise<unknown> } } {
  if (typeof value !== "object" || value === null || !("context" in value)) return false;
  const context = value.context;
  return (
    typeof context === "object" &&
    context !== null &&
    "json" in context &&
    typeof context.json === "function"
  );
}

async function serverMessage(error: unknown): Promise<{ message?: string; status?: number }> {
  if (!hasJsonContext(error)) return {};
  try {
    const body = await error.context.json();
    const nested =
      typeof body === "object" && body !== null && "error" in body ? body.error : undefined;
    const message =
      typeof nested === "string"
        ? nested
        : typeof nested === "object" && nested !== null && "message" in nested
          ? String(nested.message)
          : undefined;
    return { message, status: error.context.status };
  } catch {
    return { status: error.context.status };
  }
}

/** Traduz a mensagem técnica em um erro com tipo e texto para o cliente. */
export function classifyPortalError(message: string | undefined, status?: number): PortalError {
  const text = message ?? "";
  if (/sess[aã]o/i.test(text) && /expir|inv[aá]lid/i.test(text)) {
    return new PortalError(
      "SESSION_EXPIRED",
      "Sua sessão expirou. Por segurança, confirme seus dados de novo.",
    );
  }
  if (status === 401) {
    return new PortalError(
      "SESSION_EXPIRED",
      "Sua sessão expirou. Por segurança, confirme seus dados de novo.",
    );
  }
  if (/bloque/i.test(text)) {
    return new PortalError(
      "BLOCKED",
      "Muitas tentativas. Aguarde alguns minutos e peça um novo código.",
    );
  }
  if (/c[oó]digo/i.test(text) && /inv[aá]lid|expir/i.test(text)) {
    return new PortalError("INVALID_CODE", "Código incorreto ou vencido. Confira e tente de novo.");
  }
  if (/failed to fetch|network|fetch failed|load failed/i.test(text)) {
    return new PortalError(
      "NETWORK",
      "Sem conexão com o servidor. Verifique sua internet e tente de novo.",
    );
  }
  if (text && status !== undefined && status < 500 && !/non-2xx/i.test(text)) {
    return new PortalError("GENERIC", text);
  }
  return new PortalError(
    "GENERIC",
    "Não conseguimos atender agora. Tente de novo em alguns instantes.",
  );
}

export async function callPortal<T>(
  invoke: PortalInvoke,
  body: Record<string, unknown>,
): Promise<T> {
  let response: { data: unknown; error: unknown };
  try {
    response = await invoke(PUBLIC_PAYMENT_PORTAL_FUNCTION, { body });
  } catch (error) {
    throw classifyPortalError(error instanceof Error ? error.message : undefined);
  }
  if (response.error) {
    const { message, status } = await serverMessage(response.error);
    const fallback = response.error instanceof Error ? response.error.message : undefined;
    throw classifyPortalError(message ?? fallback, status);
  }
  return response.data as T;
}
