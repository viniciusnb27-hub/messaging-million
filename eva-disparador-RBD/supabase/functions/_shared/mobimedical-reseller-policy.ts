/**
 * Pure, integer-cent calculations for the approved MobiMedical reseller rules.
 * This module performs no database, payment-provider, or posting effects.
 */

export type ResellerBillingMode = "monthly" | "annual_upfront";

export const MOBIMEDICAL_RESELLER_REFERENCE_TERM_MONTHS = 12;
export const MOBIMEDICAL_RESELLER_MOBIMEDICAL_SHARE_BPS = 7_000;
export const MOBIMEDICAL_RESELLER_SHARE_BPS = 3_000;
export const MOBIMEDICAL_SELLER_COMMISSION_THRESHOLD_CENTS = 500_000;
export const MOBIMEDICAL_SELLER_COMMISSION_RATE_BPS = 5_000;
export const MOBIMEDICAL_MONTHLY_COMMISSION_INSTALLMENTS = 3;

export type ResellerShareCalculation = {
  referenceReservedCents: number;
  baseCents: number;
  mobiMedicalCents: number;
  resellerCents: number;
};

export type SellerCommissionContractInput = {
  id: string;
  firstPaymentAt: string;
  contractAmountCents: number;
  billingMode: ResellerBillingMode;
};

export type SellerCommissionContractResult = {
  id: string;
  firstPaymentAt: string;
  billingMode: ResellerBillingMode;
  productionCents: number;
  excessCents: number;
  commissionCents: number;
  installmentAmountsCents: number[];
};

export type SellerPeriodCommission = {
  monthlyProductionCents: number;
  thresholdCents: number;
  excessCents: number;
  totalCommissionCents: number;
  contracts: SellerCommissionContractResult[];
};

export type ResellerPolicyErrorCode =
  | "INVALID_INPUT"
  | "UNSAFE_AMOUNT"
  | "NON_POSITIVE_SHARE_BASE"
  | "UNSUPPORTED_BILLING_MODE";

export class MobimedicalResellerPolicyError extends Error {
  constructor(
    readonly code: ResellerPolicyErrorCode,
    message: string,
  ) {
    super(message);
    this.name = "MobimedicalResellerPolicyError";
  }
}

function assertSafeInteger(value: number, label: string): void {
  if (!Number.isSafeInteger(value)) {
    throw new MobimedicalResellerPolicyError("INVALID_INPUT", `${label} must be a safe integer.`);
  }
}

function assertNonNegativeSafeInteger(value: number, label: string): void {
  assertSafeInteger(value, label);
  if (value < 0) {
    throw new MobimedicalResellerPolicyError("INVALID_INPUT", `${label} must be non-negative.`);
  }
}

function assertPositiveSafeInteger(value: number, label: string): void {
  assertSafeInteger(value, label);
  if (value <= 0) {
    throw new MobimedicalResellerPolicyError("INVALID_INPUT", `${label} must be positive.`);
  }
}

function assertBillingMode(value: string): asserts value is ResellerBillingMode {
  if (value !== "monthly" && value !== "annual_upfront") {
    throw new MobimedicalResellerPolicyError(
      "UNSUPPORTED_BILLING_MODE",
      "Only monthly and annual upfront billing are supported.",
    );
  }
}

function checkedNumber(value: bigint, label: string): number {
  if (value < 0n || value > BigInt(Number.MAX_SAFE_INTEGER)) {
    throw new MobimedicalResellerPolicyError(
      "UNSAFE_AMOUNT",
      `${label} exceeds safe integer cents.`,
    );
  }
  return Number(value);
}

function roundHalfUp(numerator: bigint, denominator: bigint): bigint {
  if (numerator < 0n || denominator <= 0n) {
    throw new MobimedicalResellerPolicyError("INVALID_INPUT", "Invalid non-negative ratio.");
  }
  return (numerator * 2n + denominator) / (2n * denominator);
}

function roundBasisPointsHalfUp(amountCents: bigint, rateBps: number): bigint {
  return roundHalfUp(amountCents * BigInt(rateBps), 10_000n);
}

function assertInputObject(input: unknown, label: string): asserts input is object {
  if (input === null || typeof input !== "object" || Array.isArray(input)) {
    throw new MobimedicalResellerPolicyError("INVALID_INPUT", `${label} must be an object.`);
  }
}

function parsePaymentTime(value: unknown): number {
  if (typeof value !== "string" || !/^\d{4}-\d{2}-\d{2}(?:T.*)?$/.test(value)) {
    throw new MobimedicalResellerPolicyError(
      "INVALID_INPUT",
      "Each contract requires a valid ISO firstPaymentAt date.",
    );
  }
  const datePart = value.slice(0, 10);
  const parsedDate = Date.parse(`${datePart}T00:00:00.000Z`);
  if (
    !Number.isFinite(parsedDate) ||
    new Date(parsedDate).toISOString().slice(0, 10) !== datePart
  ) {
    throw new MobimedicalResellerPolicyError(
      "INVALID_INPUT",
      "Each contract requires a valid ISO firstPaymentAt date.",
    );
  }
  const timestamp = Date.parse(value);
  if (!Number.isFinite(timestamp)) {
    throw new MobimedicalResellerPolicyError(
      "INVALID_INPUT",
      "Each contract requires a valid ISO firstPaymentAt date.",
    );
  }
  return timestamp;
}

/** Calculate the reconciled-cash share after tax and the applicable LSX reserve. */
export function calculateResellerShare(input: {
  receivedCents: number;
  taxCents: number;
  referenceUnitCents: number;
  lives: number;
  billingMode: ResellerBillingMode;
}): ResellerShareCalculation {
  assertInputObject(input, "input");
  assertPositiveSafeInteger(input.receivedCents, "receivedCents");
  assertNonNegativeSafeInteger(input.taxCents, "taxCents");
  assertPositiveSafeInteger(input.referenceUnitCents, "referenceUnitCents");
  assertPositiveSafeInteger(input.lives, "lives");
  assertBillingMode(input.billingMode);

  if (input.taxCents > input.receivedCents) {
    throw new MobimedicalResellerPolicyError(
      "INVALID_INPUT",
      "taxCents cannot exceed receivedCents.",
    );
  }

  const referenceMonths = input.billingMode === "annual_upfront" ? 12n : 1n;
  const referenceReserved =
    BigInt(input.referenceUnitCents) * BigInt(input.lives) * referenceMonths;
  const referenceReservedCents = checkedNumber(referenceReserved, "referenceReservedCents");
  const base = BigInt(input.receivedCents) - BigInt(input.taxCents) - referenceReserved;
  if (base <= 0n) {
    throw new MobimedicalResellerPolicyError(
      "NON_POSITIVE_SHARE_BASE",
      "The share base must be positive; explicit business review is required.",
    );
  }

  const mobiMedical = roundBasisPointsHalfUp(base, MOBIMEDICAL_RESELLER_MOBIMEDICAL_SHARE_BPS);
  const reseller = base - mobiMedical;
  return {
    referenceReservedCents,
    baseCents: checkedNumber(base, "baseCents"),
    mobiMedicalCents: checkedNumber(mobiMedical, "mobiMedicalCents"),
    resellerCents: checkedNumber(reseller, "resellerCents"),
  };
}

/** Convert a contract value to monthly-equivalent new paid MRR in integer cents. */
export function getMonthlyEquivalentProduction(input: {
  contractAmountCents: number;
  billingMode: ResellerBillingMode;
}): number {
  assertInputObject(input, "input");
  assertPositiveSafeInteger(input.contractAmountCents, "contractAmountCents");
  assertBillingMode(input.billingMode);
  if (input.billingMode === "monthly") return input.contractAmountCents;
  return checkedNumber(
    roundHalfUp(
      BigInt(input.contractAmountCents),
      BigInt(MOBIMEDICAL_RESELLER_REFERENCE_TERM_MONTHS),
    ),
    "monthlyEquivalentProductionCents",
  );
}

/**
 * Calculate one seller's new-paid-MRR commission for a monthly close. Results
 * are returned in first-payment order. Only the marginal production above the
 * R$ 5,000 threshold is attributed to each source contract.
 */
export function buildSellerPeriodCommission(
  contracts: readonly SellerCommissionContractInput[],
): SellerPeriodCommission {
  if (!Array.isArray(contracts)) {
    throw new MobimedicalResellerPolicyError("INVALID_INPUT", "contracts must be an array.");
  }

  const seenIds = new Set<string>();
  const sorted = contracts.map((contract) => {
    if (!contract || typeof contract !== "object") {
      throw new MobimedicalResellerPolicyError("INVALID_INPUT", "Each contract must be an object.");
    }
    if (typeof contract.id !== "string" || contract.id.trim().length === 0) {
      throw new MobimedicalResellerPolicyError("INVALID_INPUT", "Each contract requires an id.");
    }
    if (seenIds.has(contract.id)) {
      throw new MobimedicalResellerPolicyError("INVALID_INPUT", "Contract ids must be unique.");
    }
    seenIds.add(contract.id);
    const paymentTime = parsePaymentTime(contract.firstPaymentAt);

    const productionCents = getMonthlyEquivalentProduction({
      contractAmountCents: contract.contractAmountCents,
      billingMode: contract.billingMode,
    });
    return {
      ...contract,
      paymentTime,
      productionCents,
    };
  });

  sorted.sort(
    (left, right) =>
      left.paymentTime - right.paymentTime ||
      (left.id < right.id ? -1 : left.id > right.id ? 1 : 0),
  );

  const threshold = BigInt(MOBIMEDICAL_SELLER_COMMISSION_THRESHOLD_CENTS);
  let cumulativeProduction = 0n;
  let cumulativeExcess = 0n;
  let cumulativeCommission = 0n;
  const mappedContracts: SellerCommissionContractResult[] = sorted.map((contract) => {
    const production = BigInt(contract.productionCents);
    cumulativeProduction += production;
    const currentExcess = cumulativeProduction > threshold ? cumulativeProduction - threshold : 0n;
    const previousExcess = cumulativeExcess;
    cumulativeExcess = currentExcess;
    const contractExcess = currentExcess - previousExcess;

    const previousCommission = cumulativeCommission;
    cumulativeCommission = roundBasisPointsHalfUp(
      cumulativeExcess,
      MOBIMEDICAL_SELLER_COMMISSION_RATE_BPS,
    );
    const contractCommission = cumulativeCommission - previousCommission;

    const installmentAmounts = buildInstallments(
      checkedNumber(contractCommission, "contractCommissionCents"),
      contract.billingMode,
    );
    return {
      id: contract.id,
      firstPaymentAt: contract.firstPaymentAt,
      billingMode: contract.billingMode,
      productionCents: contract.productionCents,
      excessCents: checkedNumber(contractExcess, "contractExcessCents"),
      commissionCents: checkedNumber(contractCommission, "contractCommissionCents"),
      installmentAmountsCents: installmentAmounts,
    };
  });

  const monthlyProduction = sorted.reduce(
    (sum, contract) => sum + BigInt(contract.productionCents),
    0n,
  );
  const totalExcess = monthlyProduction > threshold ? monthlyProduction - threshold : 0n;
  const totalCommission = roundBasisPointsHalfUp(
    totalExcess,
    MOBIMEDICAL_SELLER_COMMISSION_RATE_BPS,
  );

  return {
    monthlyProductionCents: checkedNumber(monthlyProduction, "monthlyProductionCents"),
    thresholdCents: MOBIMEDICAL_SELLER_COMMISSION_THRESHOLD_CENTS,
    excessCents: checkedNumber(totalExcess, "excessCents"),
    totalCommissionCents: checkedNumber(totalCommission, "totalCommissionCents"),
    contracts: mappedContracts,
  };
}

function buildInstallments(commissionCents: number, billingMode: ResellerBillingMode): number[] {
  if (commissionCents === 0) return [];
  if (billingMode === "annual_upfront") return [commissionCents];
  const amount = Math.floor(commissionCents / MOBIMEDICAL_MONTHLY_COMMISSION_INSTALLMENTS);
  return [amount, amount, commissionCents - amount * 2];
}
