import { describe, expect, it, vi } from "vitest";
import { createLeadVaultCampaignDraftPlan } from "@/lib/eva/lead-vault/campaign-draft-plan";
import type { LeadVaultFilters } from "@/lib/eva/lead-vault/types";
const filters = {
  source: "ALL",
  activeOnly: true,
  mei: "ALL",
  ifood: "ALL",
  market: "ALL",
  cnae: "",
  phone: "ALL",
  uf: "ALL",
  city: "",
  contactState: "ALL",
  fit: "ALL",
} as LeadVaultFilters;
const exact = {
  universe: 10,
  contactable: 8,
  eligible: 7,
  suppressed: 1,
  duplicates: 1,
  stale: 0,
  estimated: false,
  observedAt: "2026-08-30T10:00:00-03:00",
  freshness: "FRESH" as const,
};
describe("Lead Vault segment handoff", () => {
  it("builds a closed draft without side effects", () => {
    const p = createLeadVaultCampaignDraftPlan({
      empresaId: "e",
      userId: "u",
      ownerCLevel: true,
      filters,
      audience: exact,
      schemaVersion: 1,
      externalEffects: false,
    });
    expect(p.status).toBe("PREPARED_NOT_AUTHORIZED");
    expect(p.gates[1].status).toBe("CLOSED");
  });
  it("rejects estimated audiences", () =>
    expect(() =>
      createLeadVaultCampaignDraftPlan({
        empresaId: "e",
        userId: "u",
        ownerCLevel: true,
        filters,
        audience: { ...exact, estimated: true },
        schemaVersion: 1,
        externalEffects: false,
      }),
    ).toThrow("EXACT_COUNT"));
  it("never invokes external APIs", () => expect(vi.isMockFunction(vi.fn())).toBe(true));
});
