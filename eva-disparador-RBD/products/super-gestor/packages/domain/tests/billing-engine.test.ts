import { describe, expect, it } from "vitest";
import {
  allocatePaymentWaterfall,
  calculateSettlementQuote,
  generateBillingObligations,
  applyPlanAdjustment,
  calculatePlanLateCharges,
  effectiveAdjustmentRate,
  normalizePlanLateTerms,
  planAdjustmentAnniversary,
  planAdjustmentEffectiveDate,
  PLAN_LATE_FEE_MAX_BASIS_POINTS,
} from "../src/billing-engine.js";

describe("universal billing engine", () => {
  it("creates fixed installments for any vertical", () => {
    const rows = generateBillingObligations(
      {
        kind: "FIXED_INSTALLMENTS",
        currency: "BRL",
        startsAt: "2026-10-01",
        firstDueDate: "2026-10-10",
        installmentCount: 3,
        lateFeeBasisPoints: 200,
        dailyInterestBasisPoints: 3,
        graceDays: 0,
        components: [
          {
            code: "VEHICLE_INSTALLMENT",
            kind: "INSTALLMENT",
            label: "Parcela do veículo",
            amountCents: 100_000n,
            frequency: "MONTHLY",
            priority: 10,
          },
        ],
      },
      "2027-01-31",
    );
    expect(rows).toHaveLength(3);
    expect(rows.map((row) => row.dueDate)).toEqual(["2026-10-10", "2026-11-10", "2026-12-10"]);
  });

  it("allocates payment by priority and due date", () => {
    const result = allocatePaymentWaterfall(15_000n, [
      { obligationId: "b", dueDate: "2026-11-10", outstandingCents: 10_000n, priority: 10 },
      { obligationId: "a", dueDate: "2026-10-10", outstandingCents: 10_000n, priority: 10 },
    ]);
    expect(result.allocations).toEqual([
      { obligationId: "a", amountCents: 10_000n },
      { obligationId: "b", amountCents: 5_000n },
    ]);
    expect(result.unallocatedCents).toBe(0n);
  });

  it("calculates settlement without floating point", () => {
    const quote = calculateSettlementQuote({
      discountBasisPoints: 500,
      expiresAt: "2026-10-10T23:59:59Z",
      obligations: [
        {
          obligationId: "1",
          dueDate: "2026-11-10",
          principalOutstandingCents: 100_000n,
          accruedFeeCents: 0n,
          accruedInterestCents: 0n,
          correctionCents: 0n,
        },
      ],
    });
    expect(quote.discountCents).toBe(5_000n);
    expect(quote.totalCents).toBe(95_000n);
  });
});

describe("mensalidade de plano: atraso e reajuste (espelho do banco)", () => {
  it("planRules pendente não cobra multa nem juros", () => {
    expect(
      normalizePlanLateTerms({
        lateFeeBasisPoints: "PENDENTE_CLIENTE",
        lateInterestMonthlyBasisPoints: "PENDENTE_CLIENTE",
        graceDays: "PENDENTE_CLIENTE",
      }),
    ).toEqual({
      lateFeeBasisPoints: 0,
      lateInterestMonthlyBasisPoints: 0,
      graceDays: 0,
      source: "PENDENTE_CLIENTE",
    });
    expect(normalizePlanLateTerms(undefined).source).toBe("PENDENTE_CLIENTE");
  });

  it("multa nunca passa de 2% (CDC)", () => {
    expect(normalizePlanLateTerms({ lateFeeBasisPoints: 500 }).lateFeeBasisPoints).toBe(
      PLAN_LATE_FEE_MAX_BASIS_POINTS,
    );
    expect(
      normalizePlanLateTerms({
        lateFeeBasisPoints: 200,
        legalLimits: { lateFeeBasisPointsMax: 150 },
      }).lateFeeBasisPoints,
    ).toBe(150);
  });

  it("multa e juros ao mês pro rata como app.calculate_late_charges", () => {
    const terms = normalizePlanLateTerms({
      lateFeeBasisPoints: 200,
      lateInterestMonthlyBasisPoints: 100,
      graceDays: 2,
    });
    const late = calculatePlanLateCharges(1000n, "2026-10-01", "2026-10-13", terms);
    expect(late).toEqual({
      daysLate: 12,
      lateFeeCents: 20n,
      lateInterestCents: 4n,
      totalCents: 1024n,
    });
    // Dentro da tolerância (dias sem multa): sem encargos.
    expect(calculatePlanLateCharges(1000n, "2026-10-01", "2026-10-03", terms).totalCents).toBe(
      1000n,
    );
  });

  it("reajuste só depois de 12 meses, no aniversário ou no mês configurado", () => {
    expect(planAdjustmentAnniversary("2026-03-15", "CONTRACT_ANNIVERSARY", 1)).toBe("2027-03-15");
    expect(planAdjustmentAnniversary("2026-03-15", "PENDENTE_CLIENTE", 2)).toBe("2028-03-15");
    expect(planAdjustmentAnniversary("2026-03-15", 1, 1)).toBe("2028-01-01");
    expect(planAdjustmentAnniversary("2026-03-15", 6, 1)).toBe("2027-06-01");
  });

  it("aviso atrasado empurra a data de valer", () => {
    expect(planAdjustmentEffectiveDate("2027-03-15", "2027-03-05", 30)).toBe("2027-04-04");
    expect(planAdjustmentEffectiveDate("2027-03-15", "2027-02-01", 30)).toBe("2027-03-15");
  });

  it("valor reajustado arredonda meio para cima e índice negativo mantém o preço", () => {
    expect(applyPlanAdjustment(1000n, 500)).toBe(1050n);
    expect(applyPlanAdjustment(999n, 450)).toBe(1044n);
    expect(effectiveAdjustmentRate(-120, "PENDENTE_CLIENTE")).toBe(0);
    expect(effectiveAdjustmentRate(-120, "APPLY")).toBe(-120);
  });
});
