import { addMoney, percentageOf } from "./money.js";
import type { MoneyCents } from "./types.js";

export type ReceivableFrequency = "ONCE" | "DAILY" | "WEEKLY" | "MONTHLY";
export type ReceivableStatus =
  "PLANNED" | "OPEN" | "PARTIALLY_PAID" | "PAID" | "OVERDUE" | "CANCELLED" | "RENEGOTIATED";

export interface ReceivableTerms {
  lateFeeBasisPoints: number;
  dailyInterestBasisPoints: number;
  graceDays: number;
  earlyDiscountBasisPoints?: number;
  earlyDiscountUntilDaysBeforeDue?: number;
  correctionCents?: MoneyCents;
}

export interface UpdatedReceivableInput {
  originalAmountCents: MoneyCents;
  paidAmountCents: MoneyCents;
  dueDate: string;
  asOfDate: string;
  terms: ReceivableTerms;
}

export interface UpdatedReceivable {
  originalAmountCents: MoneyCents;
  paidAmountCents: MoneyCents;
  principalBalanceCents: MoneyCents;
  daysLate: number;
  daysUntilDue: number;
  discountCents: MoneyCents;
  lateFeeCents: MoneyCents;
  interestCents: MoneyCents;
  correctionCents: MoneyCents;
  updatedAmountCents: MoneyCents;
  snapshot: {
    engineVersion: "1.0";
    dueDate: string;
    asOfDate: string;
    terms: {
      lateFeeBasisPoints: number;
      dailyInterestBasisPoints: number;
      graceDays: number;
      earlyDiscountBasisPoints?: number;
      earlyDiscountUntilDaysBeforeDue?: number;
      correctionCents: string;
    };
  };
}

function parseDateOnly(value: string): Date {
  if (!/^\d{4}-\d{2}-\d{2}$/.test(value)) {
    throw new Error(`Invalid date-only value: ${value}.`);
  }
  const date = new Date(`${value}T00:00:00.000Z`);
  if (Number.isNaN(date.getTime())) {
    throw new Error(`Invalid date: ${value}.`);
  }
  return date;
}

function daysBetween(from: string, to: string): number {
  const start = parseDateOnly(from).getTime();
  const end = parseDateOnly(to).getTime();
  return Math.trunc((end - start) / 86_400_000);
}

function validateTerms(terms: ReceivableTerms): void {
  for (const [name, value] of [
    ["lateFeeBasisPoints", terms.lateFeeBasisPoints],
    ["dailyInterestBasisPoints", terms.dailyInterestBasisPoints],
    ["graceDays", terms.graceDays],
    ["earlyDiscountBasisPoints", terms.earlyDiscountBasisPoints ?? 0],
    ["earlyDiscountUntilDaysBeforeDue", terms.earlyDiscountUntilDaysBeforeDue ?? 0],
  ] as const) {
    if (!Number.isSafeInteger(value) || value < 0) {
      throw new Error(`${name} must be a non-negative integer.`);
    }
  }
  if (terms.lateFeeBasisPoints > 10_000) {
    throw new Error("Late fee cannot exceed 100%.");
  }
}

export function calculateUpdatedReceivable(input: UpdatedReceivableInput): UpdatedReceivable {
  validateTerms(input.terms);
  if (input.originalAmountCents < 0n || input.paidAmountCents < 0n) {
    throw new Error("Receivable amounts cannot be negative.");
  }

  const principalBalance =
    input.originalAmountCents > input.paidAmountCents
      ? input.originalAmountCents - input.paidAmountCents
      : 0n;

  const rawDaysLate = daysBetween(input.dueDate, input.asOfDate);
  const daysLate = Math.max(0, rawDaysLate - input.terms.graceDays);
  const daysUntilDue = Math.max(0, -rawDaysLate);

  let discountCents = 0n;
  if (
    principalBalance > 0n &&
    daysUntilDue >= (input.terms.earlyDiscountUntilDaysBeforeDue ?? Number.MAX_SAFE_INTEGER) &&
    (input.terms.earlyDiscountBasisPoints ?? 0) > 0
  ) {
    discountCents = percentageOf(principalBalance, input.terms.earlyDiscountBasisPoints ?? 0);
  }

  const lateFeeCents =
    daysLate > 0 ? percentageOf(principalBalance, input.terms.lateFeeBasisPoints) : 0n;

  const dailyInterest =
    daysLate > 0
      ? percentageOf(principalBalance, input.terms.dailyInterestBasisPoints * daysLate)
      : 0n;

  const correctionCents = input.terms.correctionCents ?? 0n;

  const updatedAmount = addMoney([
    principalBalance,
    lateFeeCents,
    dailyInterest,
    correctionCents,
    -discountCents,
  ]);

  const snapshotTerms: UpdatedReceivable["snapshot"]["terms"] = {
    lateFeeBasisPoints: input.terms.lateFeeBasisPoints,
    dailyInterestBasisPoints: input.terms.dailyInterestBasisPoints,
    graceDays: input.terms.graceDays,
    correctionCents: correctionCents.toString(),
  };
  if (input.terms.earlyDiscountBasisPoints !== undefined) {
    snapshotTerms.earlyDiscountBasisPoints = input.terms.earlyDiscountBasisPoints;
  }
  if (input.terms.earlyDiscountUntilDaysBeforeDue !== undefined) {
    snapshotTerms.earlyDiscountUntilDaysBeforeDue = input.terms.earlyDiscountUntilDaysBeforeDue;
  }

  return {
    originalAmountCents: input.originalAmountCents,
    paidAmountCents: input.paidAmountCents,
    principalBalanceCents: principalBalance,
    daysLate,
    daysUntilDue,
    discountCents,
    lateFeeCents,
    interestCents: dailyInterest,
    correctionCents,
    updatedAmountCents: updatedAmount > 0n ? updatedAmount : 0n,
    snapshot: {
      engineVersion: "1.0",
      dueDate: input.dueDate,
      asOfDate: input.asOfDate,
      terms: snapshotTerms,
    },
  };
}

export interface InstallmentScheduleInput {
  principalCents: MoneyCents;
  installmentCount: number;
  firstDueDate: string;
  frequency: ReceivableFrequency;
}

export interface PlannedInstallment {
  sequence: number;
  dueDate: string;
  originalAmountCents: MoneyCents;
}

function addPeriod(dateValue: string, frequency: ReceivableFrequency, periods: number): string {
  const date = parseDateOnly(dateValue);
  if (frequency === "ONCE") return dateValue;
  if (frequency === "DAILY") {
    date.setUTCDate(date.getUTCDate() + periods);
  } else if (frequency === "WEEKLY") {
    date.setUTCDate(date.getUTCDate() + periods * 7);
  } else {
    const originalDay = date.getUTCDate();
    date.setUTCDate(1);
    date.setUTCMonth(date.getUTCMonth() + periods);
    const lastDay = new Date(
      Date.UTC(date.getUTCFullYear(), date.getUTCMonth() + 1, 0),
    ).getUTCDate();
    date.setUTCDate(Math.min(originalDay, lastDay));
  }
  return date.toISOString().slice(0, 10);
}

export function createInstallmentSchedule(input: InstallmentScheduleInput): PlannedInstallment[] {
  if (input.principalCents <= 0n) {
    throw new Error("Principal must be positive.");
  }
  if (!Number.isSafeInteger(input.installmentCount) || input.installmentCount <= 0) {
    throw new Error("Installment count must be a positive integer.");
  }
  if (input.frequency === "ONCE" && input.installmentCount !== 1) {
    throw new Error("ONCE frequency requires exactly one installment.");
  }

  const count = BigInt(input.installmentCount);
  const base = input.principalCents / count;
  const remainder = input.principalCents % count;

  return Array.from({ length: input.installmentCount }, (_, index) => ({
    sequence: index + 1,
    dueDate: addPeriod(input.firstDueDate, input.frequency, index),
    originalAmountCents: base + (BigInt(index) < remainder ? 1n : 0n),
  }));
}
