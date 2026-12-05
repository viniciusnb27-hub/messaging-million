import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";
import {
  buildInstallmentSchedule,
  calculateLateCharges,
  pricePaymentCents,
  type AmortizationMethod,
  type ScheduleFrequency,
} from "../src/financing.js";

interface GoldenScheduleCase {
  code: string;
  input: {
    principalCents: number;
    installmentCount: number;
    firstDueDate: string;
    frequency: ScheduleFrequency;
    financingMonthlyRateBasisPoints: number;
    amortizationMethod: AmortizationMethod;
  };
  expected: {
    paymentCents: number | null;
    totalAmountCents: number;
    totalInterestCents: number;
    installments: Array<{
      sequence: number;
      dueDate: string;
      amountCents: number;
      principalCents: number;
      interestCents: number;
      balanceAfterCents: number;
    }>;
  };
}

interface GoldenLateCase {
  code: string;
  input: {
    originalAmountCents: number;
    dueDate: string;
    referenceDate: string;
    lateFeeBasisPoints: number;
    lateInterestMonthlyBasisPoints: number;
    graceDays: number;
  };
  expected: {
    daysLate: number;
    lateFeeCents: number;
    lateInterestCents: number;
    totalCents: number;
  };
}

interface GoldenFile {
  schedules: GoldenScheduleCase[];
  lateCharges: GoldenLateCase[];
}

const goldenUrl = new URL("../../../config/golden-tests/financing-price.json", import.meta.url);
const pgTapUrl = new URL(
  "../../../supabase/tests/005_financing_price_golden.test.sql",
  import.meta.url,
);
const golden = JSON.parse(readFileSync(goldenUrl, "utf8")) as GoldenFile;

describe("golden tests de juros (TypeScript x SQL)", () => {
  it("cobre prazos de 1 a 60 parcelas e taxas de 0 a 5% a.m.", () => {
    const counts = golden.schedules.map((item) => item.input.installmentCount);
    const rates = golden.schedules.map((item) => item.input.financingMonthlyRateBasisPoints);
    expect(Math.min(...counts)).toBe(1);
    expect(Math.max(...counts)).toBe(60);
    expect(Math.min(...rates)).toBe(0);
    expect(Math.max(...rates)).toBe(500);
  });

  it.each(golden.schedules.map((item) => [item.code, item] as const))(
    "cronograma %s confere com buildInstallmentSchedule",
    (_code, item) => {
      const schedule = buildInstallmentSchedule({
        ...item.input,
        principalCents: BigInt(item.input.principalCents),
      });
      expect(
        schedule.map((row) => ({
          sequence: row.sequence,
          dueDate: row.dueDate,
          amountCents: Number(row.amountCents),
          principalCents: Number(row.principalCents),
          interestCents: Number(row.interestCents),
          balanceAfterCents: Number(row.balanceAfterCents),
        })),
      ).toEqual(item.expected.installments);

      const principalSum = schedule.reduce((sum, row) => sum + row.principalCents, 0n);
      expect(principalSum).toBe(BigInt(item.input.principalCents));
      expect(schedule.at(-1)?.balanceAfterCents).toBe(0n);
      expect(Number(schedule.reduce((sum, row) => sum + row.amountCents, 0n))).toBe(
        item.expected.totalAmountCents,
      );
      expect(Number(schedule.reduce((sum, row) => sum + row.interestCents, 0n))).toBe(
        item.expected.totalInterestCents,
      );

      const payment =
        item.input.financingMonthlyRateBasisPoints > 0
          ? Number(
              pricePaymentCents(
                BigInt(item.input.principalCents),
                item.input.financingMonthlyRateBasisPoints,
                item.input.installmentCount,
              ),
            )
          : null;
      expect(payment).toBe(item.expected.paymentCents);
    },
  );

  it.each(golden.lateCharges.map((item) => [item.code, item] as const))(
    "encargos %s conferem com calculateLateCharges",
    (_code, item) => {
      const result = calculateLateCharges({
        originalAmountCents: BigInt(item.input.originalAmountCents),
        dueDate: item.input.dueDate,
        referenceDate: item.input.referenceDate,
        terms: {
          lateFeeBasisPoints: item.input.lateFeeBasisPoints,
          lateInterestMonthlyBasisPoints: item.input.lateInterestMonthlyBasisPoints,
          graceDays: item.input.graceDays,
        },
      });
      expect({
        daysLate: result.daysLate,
        lateFeeCents: Number(result.lateFeeCents),
        lateInterestCents: Number(result.lateInterestCents),
        totalCents: Number(result.totalCents),
      }).toEqual(item.expected);
    },
  );

  it("o teste pgTAP usa exatamente o mesmo JSON", () => {
    const sql = readFileSync(pgTapUrl, "utf8");
    const match = /-- golden-json:begin\s*\$golden\$([\s\S]*?)\$golden\$\s*-- golden-json:end/.exec(
      sql,
    );
    expect(match, "bloco golden-json não encontrado no pgTAP").not.toBeNull();
    expect(JSON.parse(match?.[1] ?? "null")).toEqual(golden);
  });
});
