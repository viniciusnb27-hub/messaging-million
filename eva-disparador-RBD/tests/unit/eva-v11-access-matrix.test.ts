import { describe, expect, it } from "vitest";
import { EVA_V11_MODULES } from "@/lib/eva/v11/modules";

const personas: Record<string, string[]> = {
  ceo: ["*"],
  finance_manager: [
    "finance.management.read",
    "finance.management.manage",
    "finance.dre.read",
    "finance.centers.read",
    "finance.centers.manage",
    "finance.units.read",
    "finance.units.manage",
    "finance.payables.manage",
    "finance.receivables.read",
    "finance.debt.read",
    "finance.debt.manage",
    "finance.cash.read",
    "finance.budget.read",
    "finance.budget.manage",
    "finance.planning.read",
    "finance.planning.manage",
    "finance.closing.manage",
    "franchise.read.all",
    "bi.finance.read",
  ],
  mcc_manager: [
    "sales.workspace.read",
    "goals.read",
    "goals.manage",
    "campaign.read",
    "campaign.manage",
  ],
  mcc_manager_finance_reporting_readonly: [
    "sales.workspace.read",
    "goals.read",
    "goals.manage",
    "campaign.read",
    "campaign.manage",
    "finance.reporting.read",
  ],
  supervisor: [
    "sales.workspace.read",
    "sales.claim",
    "goals.read",
    "inbox.read",
    "inbox.takeover",
    "inbox.send",
  ],
  seller: [
    "sales.workspace.read",
    "sales.claim",
    "sales.proposal.manage",
    "inbox.read",
    "inbox.takeover",
    "inbox.send",
  ],
  franchise_owner: [
    "franchise.own.read",
    "franchise.finance.own.read",
    "franchise.finance.own.manage",
    "franchise.bi.own.read",
    "goals.read",
  ],
  legal_tenders: ["legal.tenders.read", "legal.tenders.manage"],
};

function canAccess(persona: string, moduleKey: string) {
  const module = EVA_V11_MODULES.find((item) => item.key === moduleKey);
  if (!module) throw new Error(`unknown_module:${moduleKey}`);
  const caps = personas[persona] ?? [];
  return caps.includes("*") || caps.includes(module.capability);
}

describe("EVA V11 access matrix", () => {
  it("CEO can access every V11 module when flags are enabled", () => {
    for (const module of EVA_V11_MODULES) expect(canAccess("ceo", module.key)).toBe(true);
  });

  it("finance manager gets finance including planning intelligence but not HR/legal by default", () => {
    for (const key of [
      "finance.management",
      "finance.dre",
      "finance.centers",
      "finance.units",
      "finance.debts",
      "finance.cash",
      "finance.budget",
      "finance.planning",
    ]) {
      expect(canAccess("finance_manager", key)).toBe(true);
    }
    expect(canAccess("finance_manager", "management.hr")).toBe(false);
    expect(canAccess("finance_manager", "legal.tenders")).toBe(false);
  });

  it("seller only receives the planned seller workspace among sensitive V11 modules", () => {
    expect(canAccess("seller", "seller.home")).toBe(true);
    expect(canAccess("seller", "finance.dre")).toBe(false);
    expect(canAccess("seller", "finance.planning")).toBe(false);
    expect(canAccess("seller", "management.bi")).toBe(false);
    expect(canAccess("seller", "franchise.finance")).toBe(false);
  });

  it("marketing reporting remains a distinct read-only finance authority", () => {
    const caps = personas.mcc_manager_finance_reporting_readonly;
    expect(caps).toContain("finance.reporting.read");
    expect(
      caps.some(
        (capability) => capability.startsWith("finance.") && capability.endsWith(".manage"),
      ),
    ).toBe(false);
    expect(caps).not.toContain("finance.cash.read");
    expect(caps).not.toContain("finance.receivables.read");
    expect(caps).not.toContain("finance.planning.read");
  });

  it("franchise owner stays unit-scoped and out of corporate finance/BI", () => {
    expect(canAccess("franchise_owner", "franchise.home")).toBe(true);
    expect(canAccess("franchise_owner", "franchise.finance")).toBe(true);
    expect(canAccess("franchise_owner", "franchise.bi")).toBe(true);
    expect(canAccess("franchise_owner", "finance.dre")).toBe(false);
    expect(canAccess("franchise_owner", "finance.planning")).toBe(false);
    expect(canAccess("franchise_owner", "management.bi")).toBe(false);
  });

  it("legal/tenders persona cannot inherit corporate finance", () => {
    expect(canAccess("legal_tenders", "legal.tenders")).toBe(true);
    expect(canAccess("legal_tenders", "finance.dre")).toBe(false);
    expect(canAccess("legal_tenders", "finance.planning")).toBe(false);
    expect(canAccess("legal_tenders", "management.hr")).toBe(false);
  });

  it("keeps integrations and orchestra inside executive capability", () => {
    for (const key of ["admin.integrations", "automation.orchestra"]) {
      expect(canAccess("ceo", key)).toBe(true);
      expect(canAccess("finance_manager", key)).toBe(false);
      expect(canAccess("seller", key)).toBe(false);
      expect(canAccess("franchise_owner", key)).toBe(false);
    }
  });
});
