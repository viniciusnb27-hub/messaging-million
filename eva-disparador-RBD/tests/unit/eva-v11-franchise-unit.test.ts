import { describe, expect, it } from "vitest";
import {
  buildFranchiseUnitView,
  normalizeFranchiseUnitSummary,
} from "@/lib/eva/v11/franchise-unit";

describe("EVA V11 franchise unit", () => {
  it("builds the unit workspace from the existing unit read model", () => {
    const summary = normalizeFranchiseUnitSummary({
      unit: {
        id: "unit-1",
        code: "MOBI-SP",
        name: "Mobi Sao Paulo",
        ownershipPercent: 30,
        externalShareBps: 3000,
      },
      team: [
        { userId: "angelica", name: "Angelica", active: true },
        { userId: "juliana", name: "Juliana", active: true },
        { userId: "old", name: "Antigo", active: false },
      ],
      customers: { total: 12, activeContracts: 9, grossContractedCents: 4500000 },
      share: { accruedCents: 1335000, paidCents: 300000 },
    });

    expect(summary).not.toBeNull();
    const view = buildFranchiseUnitView(summary!);

    expect(view.activeTeam).toHaveLength(2);
    expect(view.sharePendingCents).toBe(1035000);
    expect(view.customers).toMatchObject({ total: 12, activeContracts: 9 });
  });

  it("rejects malformed unit payloads and clamps non-negative financial values", () => {
    expect(normalizeFranchiseUnitSummary({ unit: { id: "" } })).toBeNull();

    const summary = normalizeFranchiseUnitSummary({
      unit: { id: "unit-1", name: "Mobi" },
      team: [{ userId: "missing-name", active: true }, "invalid"],
      customers: { total: -5, activeContracts: -3, grossContractedCents: -1 },
      share: { accruedCents: -1, paidCents: 50 },
    });

    expect(summary).toMatchObject({
      team: [],
      customers: { total: 0, activeContracts: 0, grossContractedCents: 0 },
      share: { accruedCents: 0, paidCents: 50 },
    });
    expect(buildFranchiseUnitView(summary!).sharePendingCents).toBe(0);
  });
});
