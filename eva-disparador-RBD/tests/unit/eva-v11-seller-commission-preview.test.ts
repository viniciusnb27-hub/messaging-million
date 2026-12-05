import { describe, expect, it } from "vitest";
import { getSellerCommissionPreviewProgress } from "@/lib/eva/v11/read-models";

describe("EVA V11 seller commission preview", () => {
  it("shows the amount still required before the commissionable band", () => {
    expect(
      getSellerCommissionPreviewProgress({
        totalProductionCents: 750_000,
        thresholdCents: 1_000_000,
        excessCents: 0,
      }),
    ).toEqual({
      thresholdProgressPercent: 75,
      thresholdRemainingCents: 250_000,
      commissionableStarted: false,
    });
  });

  it("caps visual threshold progress after production crosses the band", () => {
    expect(
      getSellerCommissionPreviewProgress({
        totalProductionCents: 1_700_000,
        thresholdCents: 1_000_000,
        excessCents: 700_000,
      }),
    ).toEqual({
      thresholdProgressPercent: 100,
      thresholdRemainingCents: 0,
      commissionableStarted: true,
    });
  });

  it("treats a zero threshold as fully reached without dividing by zero", () => {
    expect(
      getSellerCommissionPreviewProgress({
        totalProductionCents: 0,
        thresholdCents: 0,
        excessCents: 0,
      }),
    ).toEqual({
      thresholdProgressPercent: 100,
      thresholdRemainingCents: 0,
      commissionableStarted: false,
    });
  });
});
