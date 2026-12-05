import type { LeadVaultFilters, LeadVaultSegmentResult } from "./types";
export type LeadVaultCampaignDraftPlan = {
  status: "PREPARED_NOT_AUTHORIZED";
  readOnly: true;
  externalEffects: false;
  empresaId: string;
  userId: string;
  filters: LeadVaultFilters;
  filterSchemaVersion: 1;
  audience: LeadVaultSegmentResult;
  gates: readonly { id: string; status: "CLOSED"; detail: string }[];
};
export function createLeadVaultCampaignDraftPlan(input: {
  empresaId: string;
  userId: string;
  ownerCLevel: true;
  filters: LeadVaultFilters;
  audience: LeadVaultSegmentResult;
  schemaVersion: 1;
  externalEffects: false;
}): LeadVaultCampaignDraftPlan {
  if (!input.empresaId || !input.userId || input.ownerCLevel !== true)
    throw new Error("LEAD_VAULT_CONTEXT_REQUIRED");
  if (input.schemaVersion !== 1 || input.externalEffects !== false)
    throw new Error("LEAD_VAULT_CONTRACT_REQUIRED");
  if (input.audience.estimated || input.audience.freshness !== "FRESH")
    throw new Error("LEAD_VAULT_EXACT_COUNT_REQUIRED");
  return {
    status: "PREPARED_NOT_AUTHORIZED",
    readOnly: true,
    externalEffects: false,
    empresaId: input.empresaId,
    userId: input.userId,
    filters: input.filters,
    filterSchemaVersion: 1,
    audience: input.audience,
    gates: [
      { id: "approval", status: "CLOSED", detail: "Aprovação humana separada não registrada." },
      {
        id: "dispatch",
        status: "CLOSED",
        detail: "Nenhuma fila, provider, blast, email ou destinatário foi criado.",
      },
    ],
  };
}
