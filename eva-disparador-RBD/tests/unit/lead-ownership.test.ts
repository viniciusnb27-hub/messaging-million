import { readFileSync } from "node:fs";
import { describe, expect, it, vi } from "vitest";

vi.mock("@/integrations/supabase/client", () => ({ supabase: {} }));

import {
  EMPTY_LEAD_OWNERSHIP_FILTERS,
  applyLeadAttributionFilters,
  describeCommission,
  describeLeadOwner,
  idsOfClients,
  idsWithStatus,
  isMissingFunctionError,
  matchesLeadOwnershipFilters,
  parseClientStatusRows,
  readLeadAttribution,
  type LeadAttribution,
} from "@/lib/eva/lead-ownership";
import { CLIENT_STATUSES, type ClientStatus } from "@/components/eva/ds/client-status";
import { STATUS_OPTIONS } from "@/components/eva/ds/filter-options";

const revenda: LeadAttribution = {
  channel: "ANUNCIO_META",
  utm_source: "facebook",
  utm_medium: "cpc",
  utm_campaign: "outubro",
  utm_content: null,
  utm_term: null,
  campaign_id: null,
  owner_kind: "REVENDA",
  owner_id: "11111111-1111-4111-8111-111111111111",
  owner: "REVENDA:11111111-1111-4111-8111-111111111111",
  owner_label: "Revenda X",
  generates_commission: true,
  commission_beneficiary: "REVENDA:11111111-1111-4111-8111-111111111111",
  commission_rule: "REVENDA_30_LIQUIDO",
  cost_center_code: "ANUNCIO_META/outubro",
  cost_center_id: null,
  cost_center_name: null,
};

describe("lead ownership", () => {
  it("não usa embed de eva_lead_attribution em crm_leads (sem FK, daria 400)", () => {
    const source = readFileSync("src/components/eva/LeadOwnershipPortfolio.tsx", "utf8");
    expect(source).not.toContain("eva_lead_attribution!");
    expect(source).not.toContain("eva_lead_attribution(");
  });

  it("applies server filters on the attribution table", () => {
    const calls: string[] = [];
    const request = {
      eq(column: string, value: unknown) {
        calls.push(`eq ${column}=${String(value)}`);
        return request;
      },
      ilike(column: string, pattern: string) {
        calls.push(`ilike ${column}=${pattern}`);
        return request;
      },
    };
    applyLeadAttributionFilters(request, {
      ...EMPTY_LEAD_OWNERSHIP_FILTERS,
      channel: "ANUNCIO_META",
      ownerKind: "REVENDA",
      costCenter: " meta,(x)% ",
    });
    expect(calls).toEqual([
      "eq channel=ANUNCIO_META",
      "eq owner_kind=REVENDA",
      "ilike cost_center_code=%metax%",
    ]);
  });

  it("describes owner and commission in plain Portuguese", () => {
    expect(describeLeadOwner(revenda)).toBe("Revenda: Revenda X");
    expect(describeCommission(revenda)).toContain("30% de (recebido − imposto − custo LSX)");
    const eva = { ...revenda, owner_kind: "EVA_INTERNO" as const, generates_commission: false };
    expect(describeLeadOwner(eva)).toBe("Eva (interno)");
    expect(describeCommission(eva)).toBe("Sem comissão (canal próprio)");
    expect(describeLeadOwner(null)).toBe("—");
  });

  it("reads the one-to-one embed as object or array", () => {
    expect(readLeadAttribution(revenda)?.owner_label).toBe("Revenda X");
    expect(readLeadAttribution([revenda])?.owner_label).toBe("Revenda X");
    expect(readLeadAttribution(null)).toBeNull();
    expect(readLeadAttribution([])).toBeNull();
  });

  it("treats a missing status function as unavailable, not as an error", () => {
    expect(isMissingFunctionError({ code: "PGRST202" })).toBe(true);
    expect(isMissingFunctionError({ code: "42883" })).toBe(true);
    expect(isMissingFunctionError({ code: "42501" })).toBe(false);
  });

  it("parses statuses and ignores unknown values", () => {
    const map = parseClientStatusRows([
      { client_id: "a", status: "PAGANTE" },
      { client_id: "b", status: "TRIAL" },
      { client_id: "c", status: "CORTESIA" },
    ]);
    expect([...map]).toEqual([
      ["a", "PAGANTE"],
      ["c", "CORTESIA"],
    ]);
    expect(idsWithStatus({ available: true, byClient: map }, "CORTESIA")).toEqual({
      ids: ["c"],
      truncated: false,
    });
  });

  it("clientes de verdade excluem a oportunidade e a lista de status é a única do app", () => {
    const byClient = new Map<string, ClientStatus>([
      ["a", "PAGANTE"],
      ["b", "OPORTUNIDADE"],
      ["c", "DEGUSTACAO"],
    ]);
    expect(idsOfClients({ available: true, byClient })).toEqual({
      ids: ["a", "c"],
      truncated: false,
    });
    expect(idsWithStatus({ available: true, byClient }, "OPORTUNIDADE").ids).toEqual(["b"]);
    expect(CLIENT_STATUSES).toContain("OPORTUNIDADE");
    expect(STATUS_OPTIONS.map((option) => option.value)).toEqual([...CLIENT_STATUSES]);
  });

  it("filters loaded rows by status, channel, owner and cost center", () => {
    const f = EMPTY_LEAD_OWNERSHIP_FILTERS;
    expect(matchesLeadOwnershipFilters(f, null, null)).toBe(true);
    expect(matchesLeadOwnershipFilters({ ...f, status: "PAGANTE" }, revenda, "CORTESIA")).toBe(
      false,
    );
    expect(matchesLeadOwnershipFilters({ ...f, channel: "SITE" }, revenda, null)).toBe(false);
    expect(matchesLeadOwnershipFilters({ ...f, ownerId: revenda.owner_id! }, revenda, null)).toBe(
      true,
    );
    expect(matchesLeadOwnershipFilters({ ...f, costCenter: "OUTUBRO" }, revenda, null)).toBe(true);
    expect(matchesLeadOwnershipFilters({ ...f, channel: "SITE" }, null, null)).toBe(false);
  });
});

describe("lead owner transfer errors", () => {
  it("maps database codes to plain Portuguese", async () => {
    const { describeLeadOwnerTransferError } = await import("@/lib/eva/lead-ownership");
    expect(describeLeadOwnerTransferError({ message: "lead_owner_transfer_forbidden" })).toBe(
      "Só a Diretoria ou um admin da empresa troca o dono do lead.",
    );
    expect(describeLeadOwnerTransferError({ message: "boom" })).toBe(
      "Não foi possível trocar o dono do lead.",
    );
  });
});
