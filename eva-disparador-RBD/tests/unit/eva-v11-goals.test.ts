import { describe, expect, it } from "vitest";
import { buildGoalsView, formatGoalOwnerType, normalizeGoalsSummary } from "@/lib/eva/v11/goals";

describe("EVA V11 goals", () => {
  it("builds operational goal totals from the existing read model", () => {
    const summary = normalizeGoalsSummary({
      periodMonth: "2026-08-01",
      assignments: [
        {
          ownerType: "seller",
          ownerId: "angelica",
          metricKey: "contracted_revenue",
          targetCents: 120000,
          rampPercent: 50,
          effectiveTargetCents: 60000,
        },
        {
          ownerType: "seller",
          ownerId: "juliana",
          metricKey: "contracted_revenue",
          targetCents: 200000,
          rampPercent: 100,
          effectiveTargetCents: 200000,
        },
        {
          ownerType: "team",
          ownerId: "commercial",
          metricKey: "new_customers",
          targetCents: 40000,
          rampPercent: 100,
          effectiveTargetCents: 40000,
        },
      ],
    });

    const view = buildGoalsView(summary);

    expect(view.metrics).toEqual({
      assignmentCount: 3,
      ownerCount: 3,
      targetCents: 360000,
      effectiveTargetCents: 300000,
      averageRampPercent: 250 / 3,
    });
    expect(view.byMetric).toEqual([
      {
        metricKey: "contracted_revenue",
        assignmentCount: 2,
        ownerCount: 2,
        targetCents: 320000,
        effectiveTargetCents: 260000,
      },
      {
        metricKey: "new_customers",
        assignmentCount: 1,
        ownerCount: 1,
        targetCents: 40000,
        effectiveTargetCents: 40000,
      },
    ]);
    expect(formatGoalOwnerType("seller")).toBe("Vendedores");
  });

  it("rejects malformed read-model assignments", () => {
    const summary = normalizeGoalsSummary({
      assignments: [
        { ownerType: "seller", ownerId: "u1", metricKey: "revenue", targetCents: -1 },
        {
          ownerType: "seller",
          ownerId: "",
          metricKey: "revenue",
          targetCents: 100,
          rampPercent: 1,
        },
        "invalid",
      ],
    });

    expect(summary).toEqual({ periodMonth: null, assignments: [] });
  });
});
