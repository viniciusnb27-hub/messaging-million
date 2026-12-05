import { describe, expect, it } from "vitest";
import {
  DEFAULT_CHARGE_TERMS,
  buildInstallmentSchedule,
  calculateLateCharges,
  pricePaymentCents,
  validateChargeTerms,
} from "../src/financing.js";

describe("financing", () => {
  it("calcula a parcela Price de R$ 48.000 em 24x a 1,99% a.m.", () => {
    expect(pricePaymentCents(4_800_000n, 199, 24)).toBe(253_494n);
  });

  it("fecha o cronograma Price exatamente no principal", () => {
    const schedule = buildInstallmentSchedule({
      principalCents: 4_800_000n,
      installmentCount: 24,
      firstDueDate: "2026-01-31",
      frequency: "MONTHLY",
      financingMonthlyRateBasisPoints: 199,
      amortizationMethod: "PRICE",
    });
    expect(schedule).toHaveLength(24);
    expect(schedule.reduce((sum, row) => sum + row.principalCents, 0n)).toBe(4_800_000n);
    expect(schedule.at(-1)?.balanceAfterCents).toBe(0n);
    expect(schedule[0]?.interestCents).toBe(95_520n);
    expect(schedule[1]?.dueDate).toBe("2026-02-28");
    expect(schedule[2]?.dueDate).toBe("2026-03-31");
  });

  it("sem juros divide o principal e põe o resto na primeira parcela", () => {
    const schedule = buildInstallmentSchedule({
      principalCents: 100n,
      installmentCount: 3,
      firstDueDate: "2026-01-10",
      frequency: "MONTHLY",
      financingMonthlyRateBasisPoints: 0,
      amortizationMethod: "LINEAR",
    });
    expect(schedule.map((row) => row.amountCents)).toEqual([34n, 33n, 33n]);
  });

  it("aplica multa e mora pro rata depois da carência", () => {
    const result = calculateLateCharges({
      originalAmountCents: 100_000n,
      dueDate: "2026-03-10",
      referenceDate: "2026-03-25",
      terms: { lateFeeBasisPoints: 200, lateInterestMonthlyBasisPoints: 100, graceDays: 0 },
    });
    expect(result).toEqual({
      daysLate: 15,
      lateFeeCents: 2_000n,
      lateInterestCents: 500n,
      totalCents: 102_500n,
    });
  });

  it("não cobra encargos dentro da carência", () => {
    const result = calculateLateCharges({
      originalAmountCents: 100_000n,
      dueDate: "2026-03-10",
      referenceDate: "2026-03-13",
      terms: { lateFeeBasisPoints: 200, lateInterestMonthlyBasisPoints: 100, graceDays: 3 },
    });
    expect(result.totalCents).toBe(100_000n);
  });

  it("rejeita juros de parcelamento sem Tabela Price", () => {
    expect(() =>
      validateChargeTerms({ ...DEFAULT_CHARGE_TERMS, financingMonthlyRateBasisPoints: 199 }),
    ).toThrow();
  });
});
