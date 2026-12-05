import { describe, expect, it } from "vitest";
import {
  MobimedicalResellerPolicyError,
  buildSellerPeriodCommission,
  calculateResellerShare,
  getMonthlyEquivalentProduction,
} from "../../supabase/functions/_shared/mobimedical-reseller-policy";

function expectPolicyError(action: () => unknown, code: string) {
  let thrown: unknown;
  try {
    action();
  } catch (error) {
    thrown = error;
  }
  expect(thrown).toBeInstanceOf(MobimedicalResellerPolicyError);
  expect(thrown).toMatchObject({ code });
}

describe("MobiMedical reseller share", () => {
  it("reserves one LSX reference per life for monthly receipts before splitting 70/30", () => {
    expect(
      calculateResellerShare({
        receivedCents: 10_000,
        taxCents: 1_000,
        referenceUnitCents: 690,
        lives: 2,
        billingMode: "monthly",
      }),
    ).toEqual({
      referenceReservedCents: 1_380,
      baseCents: 7_620,
      mobiMedicalCents: 5_334,
      resellerCents: 2_286,
    });
  });

  it("reserves twelve references per covered life for annual upfront receipts", () => {
    expect(
      calculateResellerShare({
        receivedCents: 30_000,
        taxCents: 3_000,
        referenceUnitCents: 690,
        lives: 2,
        billingMode: "annual_upfront",
      }),
    ).toEqual({
      referenceReservedCents: 16_560,
      baseCents: 10_440,
      mobiMedicalCents: 7_308,
      resellerCents: 3_132,
    });
  });

  it("rounds the 70% half up and assigns the remaining cents to the reseller", () => {
    expect(
      calculateResellerShare({
        receivedCents: 6,
        taxCents: 0,
        referenceUnitCents: 1,
        lives: 1,
        billingMode: "monthly",
      }),
    ).toEqual({
      referenceReservedCents: 1,
      baseCents: 5,
      mobiMedicalCents: 4,
      resellerCents: 1,
    });
  });

  it("fails closed for a non-positive base or invalid and unsafe amounts", () => {
    expectPolicyError(() => calculateResellerShare(null as never), "INVALID_INPUT");
    expectPolicyError(
      () =>
        calculateResellerShare({
          receivedCents: 1_000,
          taxCents: 100,
          referenceUnitCents: 500,
          lives: 2,
          billingMode: "monthly",
        }),
      "NON_POSITIVE_SHARE_BASE",
    );

    expectPolicyError(
      () =>
        calculateResellerShare({
          receivedCents: 100,
          taxCents: 101,
          referenceUnitCents: 1,
          lives: 1,
          billingMode: "monthly",
        }),
      "INVALID_INPUT",
    );

    expectPolicyError(
      () =>
        calculateResellerShare({
          receivedCents: Number.MAX_SAFE_INTEGER,
          taxCents: 0,
          referenceUnitCents: Number.MAX_SAFE_INTEGER,
          lives: 2,
          billingMode: "annual_upfront",
        }),
      "UNSAFE_AMOUNT",
    );
  });
});

describe("MobiMedical seller period commission", () => {
  it("uses half-up monthly-equivalent production for annual upfront contracts", () => {
    expect(
      getMonthlyEquivalentProduction({
        contractAmountCents: 600_000,
        billingMode: "annual_upfront",
      }),
    ).toBe(50_000);
    expect(
      getMonthlyEquivalentProduction({ contractAmountCents: 600_000, billingMode: "monthly" }),
    ).toBe(600_000);
    expect(
      getMonthlyEquivalentProduction({
        contractAmountCents: 6_000_006,
        billingMode: "annual_upfront",
      }),
    ).toBe(500_001);
    expect(
      buildSellerPeriodCommission([
        {
          id: "annual-6000",
          firstPaymentAt: "2026-10-01T00:00:00Z",
          contractAmountCents: 600_000,
          billingMode: "annual_upfront",
        },
      ]),
    ).toMatchObject({ monthlyProductionCents: 50_000, totalCommissionCents: 0 });
  });

  it.each([
    { productionCents: 499_999, commissionCents: 0 },
    { productionCents: 500_000, commissionCents: 0 },
    { productionCents: 500_002, commissionCents: 1 },
    { productionCents: 800_000, commissionCents: 150_000 },
  ])(
    "applies 50% only above the R$ 5,000 threshold: $productionCents",
    ({ productionCents, commissionCents }) => {
      const result = buildSellerPeriodCommission([
        {
          id: "contract-1",
          firstPaymentAt: "2026-10-01T10:00:00Z",
          contractAmountCents: productionCents,
          billingMode: "monthly",
        },
      ]);
      expect(result).toMatchObject({
        monthlyProductionCents: productionCents,
        excessCents: Math.max(productionCents - 500_000, 0),
        totalCommissionCents: commissionCents,
      });
    },
  );

  it("orders mixed billing contracts chronologically and preserves commission cents per schedule", () => {
    const result = buildSellerPeriodCommission([
      {
        id: "contract-c",
        firstPaymentAt: "2026-10-03T10:00:00Z",
        contractAmountCents: 100_000,
        billingMode: "monthly",
      },
      {
        id: "contract-b",
        firstPaymentAt: "2026-10-01T10:00:00Z",
        contractAmountCents: 1_200_000,
        billingMode: "annual_upfront",
      },
      {
        id: "contract-a",
        firstPaymentAt: "2026-10-01T10:00:00Z",
        contractAmountCents: 450_000,
        billingMode: "monthly",
      },
    ]);

    expect(result).toMatchObject({
      monthlyProductionCents: 650_000,
      thresholdCents: 500_000,
      excessCents: 150_000,
      totalCommissionCents: 75_000,
      contracts: [
        { id: "contract-a", productionCents: 450_000, excessCents: 0, commissionCents: 0 },
        {
          id: "contract-b",
          productionCents: 100_000,
          excessCents: 50_000,
          commissionCents: 25_000,
          installmentAmountsCents: [25_000],
        },
        {
          id: "contract-c",
          productionCents: 100_000,
          excessCents: 100_000,
          commissionCents: 50_000,
          installmentAmountsCents: [16_666, 16_666, 16_668],
        },
      ],
    });
    expect(
      result.contracts.reduce(
        (sum, contract) =>
          sum + contract.installmentAmountsCents.reduce((partSum, amount) => partSum + amount, 0),
        0,
      ),
    ).toBe(result.totalCommissionCents);
  });

  it("rejects duplicate ids, invalid dates, unsupported billing modes, and unsafe totals", () => {
    const contract = {
      id: "same",
      firstPaymentAt: "2026-10-01T00:00:00Z",
      contractAmountCents: 100,
      billingMode: "monthly" as const,
    };
    expectPolicyError(() => buildSellerPeriodCommission([contract, contract]), "INVALID_INPUT");
    expectPolicyError(
      () => buildSellerPeriodCommission([{ ...contract, firstPaymentAt: "not-a-date" }]),
      "INVALID_INPUT",
    );
    expectPolicyError(
      () => buildSellerPeriodCommission([{ ...contract, firstPaymentAt: "2026-02-31T00:00:00Z" }]),
      "INVALID_INPUT",
    );
    expectPolicyError(
      () =>
        buildSellerPeriodCommission([{ ...contract, billingMode: "annual_installments" as never }]),
      "UNSUPPORTED_BILLING_MODE",
    );
    expectPolicyError(
      () =>
        buildSellerPeriodCommission([
          { ...contract, contractAmountCents: Number.MAX_SAFE_INTEGER },
          { ...contract, id: "other", contractAmountCents: Number.MAX_SAFE_INTEGER },
        ]),
      "UNSAFE_AMOUNT",
    );
  });
});
