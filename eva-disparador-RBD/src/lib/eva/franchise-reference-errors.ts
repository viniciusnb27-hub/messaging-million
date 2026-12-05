/**
 * Mensagens em português para a alíquota de referência (imposto da empresa emissora).
 * O banco responde com um código curto (ex.: `tax_reference_already_exists`); aqui ele vira o
 * motivo real, sem texto técnico na tela.
 */
import {
  describeRevendaReferenceError,
  type FranchiseTaxReference,
} from "@/lib/eva/revenda-client";

function formatDate(iso: string) {
  const [year, month, day] = iso.slice(0, 10).split("-");
  return `${day}/${month}/${year}`;
}

export function formatRateBps(bps: number) {
  return `${(bps / 100).toLocaleString("pt-BR", { maximumFractionDigits: 2 })}%`;
}

/** Alíquota em vigor hoje: a mais recente cujo início já chegou (futuras ficam como agendadas). */
export function pickCurrentTaxReference(
  references: FranchiseTaxReference[] | undefined,
  today: string,
): FranchiseTaxReference | null {
  const started = (references ?? [])
    .filter((reference) => reference.effectiveFrom.slice(0, 10) <= today)
    .sort((a, b) => b.effectiveFrom.localeCompare(a.effectiveFrom));
  return started[0] ?? null;
}

/** Já existe alíquota com a mesma data de início? Evita a ida ao servidor e diz o motivo. */
export function findTaxReferenceOnDate(
  references: FranchiseTaxReference[] | undefined,
  effectiveFrom: string,
): FranchiseTaxReference | null {
  return (
    (references ?? []).find(
      (reference) => reference.effectiveFrom.slice(0, 10) === effectiveFrom.slice(0, 10),
    ) ?? null
  );
}

export function describeDuplicateTaxReference(existing: FranchiseTaxReference) {
  return `Já existe uma alíquota de ${formatRateBps(existing.rateBps)} aprovada com início em ${formatDate(existing.effectiveFrom)}. Escolha outra data de início para registrar uma nova alíquota.`;
}

const TAX_ERRORS: Array<[RegExp, string]> = [
  [
    /tax_reference_already_exists/,
    "Já existe uma alíquota aprovada com essa data de início. Escolha outra data para registrar uma nova alíquota.",
  ],
  [
    /tax_reference_invalid_input/,
    "Confira os campos: a alíquota deve estar entre 0,01% e 100% e a data de início precisa estar preenchida.",
  ],
  [
    /tax_reference_idempotency_conflict/,
    "Esta aprovação já foi enviada com outros valores. Atualize a página e tente de novo.",
  ],
  [
    /revenda_owner_required|permission denied|42501|Sem acesso/i,
    "Só o dono da empresa pode aprovar a alíquota. Peça a ele para aprovar.",
  ],
  [/JWT|not authenticated|session/i, "Sua sessão expirou. Entre de novo na Eva e tente outra vez."],
];

export function describeTaxReferenceError(cause: unknown): string {
  const message =
    cause instanceof Error
      ? cause.message
      : typeof cause === "string"
        ? cause
        : cause && typeof cause === "object" && "message" in cause
          ? String((cause as { message?: unknown }).message ?? "")
          : "";
  for (const [pattern, text] of TAX_ERRORS) if (pattern.test(message)) return text;
  // Qualquer outro código (alíquota ou LSX) usa o mapa único em português da Revenda.
  return describeRevendaReferenceError(
    cause,
    "Não foi possível aprovar a alíquota agora. Tente de novo em instantes.",
  );
}
