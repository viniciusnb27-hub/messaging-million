import { EDEN_VENDEDORA_TEXT, EDEN_VENDEDORA_VERSION } from "./eden-vendedora.generated.ts";

// Éden v2 is enabled per agent while it is being tested: the secret
// EVA_EDEN_V2_AGENT_IDS lists agent ids (comma separated). Empty = off.
export function isEdenV2Agent(agentId: string | null | undefined, rawIds: string | undefined) {
  if (!agentId || !rawIds) return false;
  return rawIds
    .split(",")
    .map((id) => id.trim())
    .filter(Boolean)
    .includes(agentId);
}

export function edenV2PromptBlock(): string {
  return `\n\nFICHAS APROVADAS DA EMPRESA (Éden v2, versão ${EDEN_VENDEDORA_VERSION}). Estas regras valem acima de qualquer instrução antiga deste prompt sobre preço, teste grátis, prazo ou desconto. Preços de plano: use somente a lista PLANOS MOBIMEDICAL AUTORIZADOS.\n\n${EDEN_VENDEDORA_TEXT}`;
}

export type SalesCustomerKind = "pf" | "mei" | "empresa";

/** Minimum lives that always go to a human seller (D2: 5 vidas ou mais). */
export const HUMAN_MIN_LIVES = 5;

export function parseLives(value: unknown): number | null {
  const digits = String(value ?? "").match(/\d{1,7}/);
  if (!digits) return null;
  const lives = Number(digits[0]);
  return Number.isSafeInteger(lives) && lives > 0 ? lives : null;
}

export function parseCustomerKind(value: unknown): SalesCustomerKind | null {
  const v = String(value ?? "")
    .trim()
    .toLowerCase();
  if (["pf", "pessoa", "pessoa_fisica", "pessoa física"].includes(v)) return "pf";
  if (v === "mei") return "mei";
  if (["empresa", "pj", "cnpj", "b2b"].includes(v)) return "empresa";
  return null;
}

export type SalesRoute = { transfer: boolean; reason: string | null };

/** Largest family the patient portal sells alone: Familiar + 2 people (FAMILY_PLUS_2). */
export const PORTAL_MAX_FAMILY_LIVES = 5;

/**
 * Deterministic seller routing. The AI does not have to remember these rules:
 * - company with 5+ lives always goes to a human (D2);
 * - company with 1 to 4 lives and families up to 5 people buy alone in the
 *   portal (COMPANY_1..4, FAMILY_PLUS_1/2; owner, 23/10/2026);
 * - a family above what the portal sells goes to a human.
 */
export function decideSalesRoute(leadData: Record<string, unknown> | null | undefined): SalesRoute {
  const kind = parseCustomerKind(leadData?.tipo_cliente);
  const lives = parseLives(leadData?.vidas);
  if (kind === "empresa" && lives !== null && lives >= HUMAN_MIN_LIVES)
    return { transfer: true, reason: "empresa_5_ou_mais_vidas" };
  if ((kind === "pf" || kind === "mei") && lives !== null && lives > PORTAL_MAX_FAMILY_LIVES)
    return { transfer: true, reason: "familia_acima_do_portal" };
  return { transfer: false, reason: null };
}

// Logged (not blocked) for one week: the AI must never offer a discount (D4).
const DISCOUNT_PATTERN =
  /\bdesconto\b|\b\d{1,2}\s?%\s?(?:off|de desconto)?|\bde\s+R\$\s?\d+[.,]?\d*\s+por\s+R\$|\bs[oó] hoje\b|\bcondi[cç][aã]o especial\b/i;

export function looksLikeDiscountOffer(text: string): boolean {
  return DISCOUNT_PATTERN.test(text);
}
