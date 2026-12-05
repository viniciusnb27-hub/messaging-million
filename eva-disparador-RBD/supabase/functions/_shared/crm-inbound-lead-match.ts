// Qual lead recebe uma entrada da API (crm-inbound-lead), a partir dos leads donos das
// identidades informadas (telefone, e-mail).
//
// Lead arquivado não é candidato: a trava do arquivamento da MobiMedical
// (private.eva_crm_mobimedical_lead_reference_guard, 20261008191500) recusa qualquer escrita
// que aponte para ele (erro 55000 crm_lead_archived_reference_denied). Quem só bate com lead
// arquivado ganha um lead novo e ativo; o arquivado fica como está (restaurar continua sendo
// o comando governado do arquivamento).

export type InboundLeadCandidate = {
  id: string;
  lifecycle_status: string | null;
};

export type InboundLeadMatch =
  | { kind: "matched"; leadId: string; archivedLeadIds: string[] }
  | { kind: "new"; archivedLeadIds: string[] }
  | { kind: "conflict" };

export function pickInboundLeadMatch(candidates: InboundLeadCandidate[]): InboundLeadMatch {
  const active = new Set<string>();
  const archived = new Set<string>();
  for (const candidate of candidates) {
    if (!candidate?.id) continue;
    if (candidate.lifecycle_status === "archived") archived.add(candidate.id);
    else active.add(candidate.id);
  }
  for (const id of active) archived.delete(id);
  const archivedLeadIds = [...archived].sort();
  if (active.size > 1) return { kind: "conflict" };
  const [leadId] = [...active];
  if (leadId) return { kind: "matched", leadId, archivedLeadIds };
  return { kind: "new", archivedLeadIds };
}
