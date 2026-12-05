import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";
import {
  isFranchiseBiSummary,
  normalizeFranchiseManagementSummary,
} from "@/lib/eva/v11/franchise-read-models";

const routes = readFileSync("src/lib/eva/v11/planned-routes.tsx", "utf8");

describe("franchise BI and management use the real RPCs", () => {
  it("routes /franquia/bi and /gestao/franquias to the dedicated pages", () => {
    expect(routes).toContain('["franchise.bi", <FranchiseBiV11Page />]');
    expect(routes).toContain('["management.franchises", <FranchiseManagementSummaryV11Page />]');
    expect(routes).not.toContain("FranchiseBiWorkspaceV11Page");
    expect(routes).not.toContain("FranchiseManagementV11Page ");
  });

  it("accepts the eva_franchise_bi_summary shape and rejects partial payloads", () => {
    const dre = { grossRevenueCents: 0, managementResultCents: 0 };
    expect(
      isFranchiseBiSummary({
        finance: { dre },
        customers: { customers: [] },
        forecast30d: { netForecastCents: 0 },
        budget: { budgetCents: 0 },
      }),
    ).toBe(true);
    expect(isFranchiseBiSummary({ finance: { dre } })).toBe(false);
    expect(isFranchiseBiSummary(null)).toBe(false);
  });

  it("normalizes eva_franchise_management_summary", () => {
    expect(normalizeFranchiseManagementSummary({ franchises: [] })).toEqual({
      franchises: [],
      shareBasisStatus: null,
    });
    expect(normalizeFranchiseManagementSummary({ rows: [] })).toBeNull();
  });
});
