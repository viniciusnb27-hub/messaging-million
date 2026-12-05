import type { LeadDuplicateCandidate, LeadIdentity } from "./types";

const MATCH_LABELS: Record<LeadDuplicateCandidate["matched_on"][number], string> = {
  phone: "telefone",
  phone_br: "telefone",
  email: "e-mail",
  cpf: "CPF",
  cnpj: "CNPJ",
};

// The legacy "phone" identity (digits only) and the canonical "phone_br" one (55 + DDD + 9)
// are usually the same number: show it once, preferring the canonical form.
export function visibleLeadIdentities(identities: LeadIdentity[]): LeadIdentity[] {
  const canonicalPhones = new Set(
    identities.filter((identity) => identity.kind === "phone_br").map((i) => i.canonical_value),
  );
  return identities.filter(
    (identity) => identity.kind !== "phone" || !canonicalPhones.has(identity.canonical_value),
  );
}

export function duplicateMatchLabel(matchedOn: LeadDuplicateCandidate["matched_on"]): string {
  const labels = [...new Set(matchedOn.map((kind) => MATCH_LABELS[kind] ?? kind))];
  return labels.length ? labels.join(", ") : "contato";
}
