import { describe, expect, it } from "vitest";
import {
  buildEvaFinanceWeeklyCompensationPayload,
  normalizeEvaFinanceWeeklyCloseOverview,
} from "@/lib/eva/v11/api";

describe("Finance weekly close commission projection", () => {
  it("sends an MEI floor and rejects floors for PJ and CLT", () => {
    const payload = buildEvaFinanceWeeklyCompensationPayload({
      empresaId: "empresa-1",
      businessUnitId: "unit-1",
      employmentType: "MEI",
      effectiveFrom: "2026-10-12",
      sourceReference: "approved-franchise-rule",
      tiers: [{ tierNumber: 1, lowerBoundCents: 0, upperBoundCents: null, rateBps: 2_500 }],
      guaranteedFloorCents: 123_456,
      guaranteedFloorPeriod: "week",
      reason: "approved configuration",
      idempotencyKey: "key-MEI",
    });
    expect(payload.p_employment_type).toBe("MEI");
    expect(payload.p_guaranteed_floor_cents).toBe(123_456);
    expect(payload.p_guaranteed_floor_period).toBe("week");
    for (const employmentType of ["PJ", "CLT"] as const) {
      expect(() =>
        buildEvaFinanceWeeklyCompensationPayload({
          empresaId: "empresa-1",
          businessUnitId: "unit-1",
          employmentType,
          effectiveFrom: "2026-10-12",
          sourceReference: "approved-franchise-rule",
          tiers: [{ tierNumber: 1, lowerBoundCents: 0, upperBoundCents: null, rateBps: 2_500 }],
          guaranteedFloorCents: 123_456,
          guaranteedFloorPeriod: "week",
          reason: "approved configuration",
          idempotencyKey: `key-${employmentType}`,
        }),
      ).toThrow("guaranteed_floor_only_for_mei");
    }
  });
});

describe("Fechamento: cronograma semanal incompleto não derruba a tela", () => {
  it("resposta vazia vira erro legível", () => {
    for (const data of [[], null, {}, { schedule: {} }]) {
      expect(() => normalizeEvaFinanceWeeklyCloseOverview(data)).toThrow(
        "O cronograma da semana não está disponível agora",
      );
    }
  });

  it("listas e contadores ausentes viram vazios", () => {
    const overview = normalizeEvaFinanceWeeklyCloseOverview({
      schedule: { weekStart: "2026-10-19", weekEnd: "2026-10-25", calendarStatus: "missing" },
    });
    expect(overview.schedule.calendarVersions).toEqual([]);
    expect(overview.pendingBasis).toEqual([]);
    expect(overview.submission).toBeNull();
    expect(overview.receiptCount).toBe(0);
    expect(overview.commissionProjectionCents).toBe("0");
  });
});
