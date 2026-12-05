import { describe, expect, it } from "vitest";
import { calculateUpdatedReceivable, createInstallmentSchedule } from "../src/receivables.js";

describe("receivables", () => {
  it("creates an exact installment schedule without losing cents", () => {
    const schedule = createInstallmentSchedule({
      principalCents: 100_00n,
      installmentCount: 3,
      firstDueDate: "2026-10-10",
      frequency: "MONTHLY",
    });

    expect(schedule).toHaveLength(3);
    expect(schedule.reduce((sum, installment) => sum + installment.originalAmountCents, 0n)).toBe(
      100_00n,
    );
    expect(schedule.map((item) => item.dueDate)).toEqual([
      "2026-10-10",
      "2026-11-10",
      "2026-12-10",
    ]);
  });

  it("updates an overdue installment deterministically", () => {
    const result = calculateUpdatedReceivable({
      originalAmountCents: 100_000n,
      paidAmountCents: 0n,
      dueDate: "2026-09-01",
      asOfDate: "2026-09-11",
      terms: {
        lateFeeBasisPoints: 200,
        dailyInterestBasisPoints: 3,
        graceDays: 0,
      },
    });

    expect(result.daysLate).toBe(10);
    expect(result.lateFeeCents).toBe(2_000n);
    expect(result.interestCents).toBe(300n);
    expect(result.updatedAmountCents).toBe(102_300n);
  });

  it("applies early discount only before the configured threshold", () => {
    const result = calculateUpdatedReceivable({
      originalAmountCents: 100_000n,
      paidAmountCents: 0n,
      dueDate: "2026-09-20",
      asOfDate: "2026-09-10",
      terms: {
        lateFeeBasisPoints: 200,
        dailyInterestBasisPoints: 3,
        graceDays: 0,
        earlyDiscountBasisPoints: 500,
        earlyDiscountUntilDaysBeforeDue: 5,
      },
    });

    expect(result.discountCents).toBe(5_000n);
    expect(result.updatedAmountCents).toBe(95_000n);
  });

  it("supports daily rental schedules", () => {
    const schedule = createInstallmentSchedule({
      principalCents: 30_000n,
      installmentCount: 3,
      firstDueDate: "2026-10-01",
      frequency: "DAILY",
    });
    expect(schedule.map((item) => item.dueDate)).toEqual([
      "2026-10-01",
      "2026-10-02",
      "2026-10-03",
    ]);
  });
});
