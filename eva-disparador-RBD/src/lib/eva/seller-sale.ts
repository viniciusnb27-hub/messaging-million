/**
 * Seller sale helpers: the Telemedicina plan options the seller picks from and the
 * translation of checkout refusals into states a seller can act on.
 *
 * Nenhum preço fica aqui: o valor mostrado ao vendedor vem sempre da cotação do servidor
 * (eva_seller_proposal_quote, o mesmo cálculo da proposta), para o vendedor nunca cotar
 * diferente do que a proposta vai cobrar. Ver fetchPersonPlanPrices em seller-proposal-client.
 */

export const PERSON_PLAN_OPTIONS = [
  { code: "INDIVIDUAL", label: "Individual", detail: "só o titular" },
  { code: "DUAL", label: "Duplo", detail: "titular + 1 pessoa" },
  { code: "FAMILY", label: "Familiar", detail: "titular + 2 pessoas" },
] as const;

/** Reads the "vidas" the AI captured in conversations.lead_data (SET_LEAD_FIELD:vidas). */
export function parseCapturedLives(value: unknown): number | null {
  if (typeof value === "number") return Number.isInteger(value) && value > 0 ? value : null;
  if (typeof value !== "string") return null;
  const match = value.match(/\d[\d.]*/);
  if (!match) return null;
  const lives = Number(match[0].replace(/\./g, ""));
  return Number.isInteger(lives) && lives > 0 ? lives : null;
}

export type CapturedLeadData = {
  lives: number | null;
  kind: "person" | "company" | null;
  hasDocument: boolean;
};

/** What the AI captured in the conversation (SET_LEAD_FIELD), read under the caller's RLS. */
export function readCapturedLeadData(raw: unknown): CapturedLeadData {
  const data =
    raw && typeof raw === "object" && !Array.isArray(raw) ? (raw as Record<string, unknown>) : {};
  const type = typeof data.tipo_cliente === "string" ? data.tipo_cliente.toLowerCase() : "";
  const lives = parseCapturedLives(data.vidas);
  return {
    lives,
    kind: /empresa|pj|cnpj/.test(type)
      ? "company"
      : /pf|pessoa|mei|fisica|física/.test(type)
        ? "person"
        : null,
    hasDocument: typeof data.cpf === "string" && data.cpf.length > 0,
  };
}

export function formatCents(cents: number) {
  return (cents / 100).toLocaleString("pt-BR", { style: "currency", currency: "BRL" });
}

/**
 * - not_released: payment is not activated yet (checkout flag off, no Asaas account or
 *   credential). Expected until the owner activates Asaas; not an error.
 * - no_permission: this account may not prepare or issue the charge.
 * - failed: anything else; the existing retry/reconcile path applies.
 */
export type SaleRefusalKind = "not_released" | "no_permission" | "failed";

const NOT_RELEASED_CODES = new Set([
  "external_effect_disabled",
  "asaas_account_not_configured",
  "asaas_credential_unavailable",
]);

export function classifySaleRefusal(status: number | null, code: string | null): SaleRefusalKind {
  if (code && NOT_RELEASED_CODES.has(code)) return "not_released";
  if (status === 423) return "not_released";
  if (status === 403 || code === "sale_preparation_actor_required") return "no_permission";
  return "failed";
}

/** Extracts HTTP status and public error code from a supabase.functions.invoke error. */
export async function readFunctionRefusal(
  error: unknown,
): Promise<{ status: number | null; code: string | null }> {
  const context =
    error && typeof error === "object" && "context" in error
      ? (error as { context: unknown }).context
      : null;
  if (typeof Response === "undefined" || !(context instanceof Response))
    return { status: null, code: null };
  let code: string | null = null;
  try {
    const payload = await context.clone().json();
    const value = payload?.error?.code;
    if (typeof value === "string" && /^[a-z0-9_]{1,80}$/.test(value)) code = value;
  } catch {
    // A body without JSON keeps only the status.
  }
  return { status: context.status, code };
}

/** Opens the lead sheet straight on the Venda tab (quote, sale draft and PIX link). */
export function sellerSaleHref(leadId: string) {
  return `/crm?lead=${encodeURIComponent(leadId)}&aba=venda`;
}
