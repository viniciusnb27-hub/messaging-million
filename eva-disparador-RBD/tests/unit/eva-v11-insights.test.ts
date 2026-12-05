import { describe, expect, it } from "vitest";
import { buildFinanceInsights, financialHealthScore, rankDrivers } from "@/lib/eva/v11/insights";

describe("EVA V11 insight engine", () => {
  it("ranks drivers by absolute financial impact", () => {
    expect(
      rankDrivers([
        { key: "a", label: "A", impactCents: -100 },
        { key: "b", label: "B", impactCents: 500 },
        { key: "c", label: "C", impactCents: -300 },
      ]).map((row) => row.key),
    ).toEqual(["b", "c", "a"]);
  });

  it("creates exception-first insights from deterministic numbers", () => {
    const insights = buildFinanceInsights({
      current: {
        managementResultCents: -500_000,
        contributionMarginCents: 800_000,
        netRevenueCents: 10_000_000,
        payablesOverdueCents: 200_000,
        runwayMonths: 0.8,
        delinquencyRatePercent: 12,
      },
      previous: {
        managementResultCents: 1_000_000,
        contributionMarginCents: 2_500_000,
        netRevenueCents: 9_500_000,
      },
      driverImpacts: [
        { key: "collections", label: "Recebimentos", impactCents: -700_000 },
        { key: "commission", label: "Comissões", impactCents: -250_000 },
      ],
    });
    expect(insights[0]?.severity).toBe("critical");
    expect(insights.map((item) => item.code)).toEqual(
      expect.arrayContaining([
        "negative_management_result",
        "low_cash_runway",
        "high_delinquency",
        "result_deterioration",
        "low_contribution_margin",
      ]),
    );
  });

  it("keeps health score bounded and explainable", () => {
    const healthy = financialHealthScore({
      contributionMarginPercent: 35,
      runwayMonths: 6,
      delinquencyRatePercent: 2,
      growthPercent: 10,
      debtServiceCoverageRatio: 2,
      top3CustomerConcentrationPercent: 25,
      dataQualityPercent: 100,
    });
    const stressed = financialHealthScore({
      contributionMarginPercent: 2,
      runwayMonths: 0.5,
      delinquencyRatePercent: 25,
      growthPercent: -20,
      debtServiceCoverageRatio: 0.2,
      top3CustomerConcentrationPercent: 80,
      dataQualityPercent: 50,
    });
    expect(healthy).toBeGreaterThan(stressed);
    expect(healthy).toBeLessThanOrEqual(100);
    expect(stressed).toBeGreaterThanOrEqual(0);
  });
});
