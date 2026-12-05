import type { MoneyCents } from "./types.js";

/**
 * Contrato compartilhado do EVA Flow para juros e taxas definidos no momento
 * em que a venda, locação ou cobrança é cadastrada.
 *
 * Todos os valores percentuais usam basis points inteiros (100 bp = 1%).
 * O SQL `app.generate_receivable_installments` deve produzir exatamente o
 * mesmo cronograma que `buildInstallmentSchedule` (ver golden tests).
 */
export type AmortizationMethod = "PRICE" | "LINEAR";
export type ScheduleFrequency = "ONCE" | "DAILY" | "WEEKLY" | "MONTHLY";

export interface ChargeTerms {
  /** Juros do parcelamento ao mês. 0 = sem juros. Só vale para frequência MONTHLY. */
  financingMonthlyRateBasisPoints: number;
  /** PRICE quando há juros; LINEAR divide o principal sem juros. */
  amortizationMethod: AmortizationMethod;
  /** Multa única por atraso, aplicada após a carência. Ex.: 200 = 2%. */
  lateFeeBasisPoints: number;
  /** Juros de mora ao mês, pro rata die (dias / 30), juros simples. Ex.: 100 = 1% a.m. */
  lateInterestMonthlyBasisPoints: number;
  /** Dias de carência antes de multa e mora. */
  graceDays: number;
  /** Desconto por pagamento até o vencimento. 0 = sem desconto. */
  earlyPaymentDiscountBasisPoints: number;
}

export const DEFAULT_CHARGE_TERMS: ChargeTerms = {
  financingMonthlyRateBasisPoints: 0,
  amortizationMethod: "LINEAR",
  lateFeeBasisPoints: 0,
  lateInterestMonthlyBasisPoints: 0,
  graceDays: 0,
  earlyPaymentDiscountBasisPoints: 0,
};

export interface ScheduleInput {
  principalCents: MoneyCents;
  installmentCount: number;
  /** Data ISO yyyy-mm-dd da primeira parcela. */
  firstDueDate: string;
  frequency: ScheduleFrequency;
  financingMonthlyRateBasisPoints: number;
  amortizationMethod: AmortizationMethod;
}

export interface ScheduledInstallment {
  sequence: number;
  dueDate: string;
  amountCents: MoneyCents;
  principalCents: MoneyCents;
  interestCents: MoneyCents;
  balanceAfterCents: MoneyCents;
}

function assertBasisPoints(name: string, value: number, max: number): void {
  if (!Number.isSafeInteger(value) || value < 0 || value > max) {
    throw new Error(`${name} deve ser um inteiro entre 0 e ${max} basis points.`);
  }
}

export function validateChargeTerms(terms: ChargeTerms): ChargeTerms {
  assertBasisPoints(
    "financingMonthlyRateBasisPoints",
    terms.financingMonthlyRateBasisPoints,
    2_000,
  );
  assertBasisPoints("lateFeeBasisPoints", terms.lateFeeBasisPoints, 10_000);
  assertBasisPoints("lateInterestMonthlyBasisPoints", terms.lateInterestMonthlyBasisPoints, 2_000);
  assertBasisPoints(
    "earlyPaymentDiscountBasisPoints",
    terms.earlyPaymentDiscountBasisPoints,
    10_000,
  );
  if (!Number.isSafeInteger(terms.graceDays) || terms.graceDays < 0 || terms.graceDays > 90) {
    throw new Error("graceDays deve ser um inteiro entre 0 e 90.");
  }
  if (terms.amortizationMethod === "LINEAR" && terms.financingMonthlyRateBasisPoints !== 0) {
    throw new Error("Juros de parcelamento exigem amortizationMethod PRICE.");
  }
  return terms;
}

function roundHalfUp(numerator: bigint, denominator: bigint): bigint {
  const quotient = numerator / denominator;
  const remainder = numerator % denominator;
  return remainder * 2n >= denominator ? quotient + 1n : quotient;
}

function addDays(iso: string, days: number): string {
  const date = new Date(`${iso}T12:00:00Z`);
  date.setUTCDate(date.getUTCDate() + days);
  return date.toISOString().slice(0, 10);
}

/** Mesmo comportamento de `date + interval 'n months'` do Postgres (fixa no último dia do mês). */
function addMonths(iso: string, months: number): string {
  const [year, month, day] = iso.split("-").map(Number) as [number, number, number];
  const targetMonthIndex = month - 1 + months;
  const targetYear = year + Math.floor(targetMonthIndex / 12);
  const targetMonth = ((targetMonthIndex % 12) + 12) % 12;
  const lastDay = new Date(Date.UTC(targetYear, targetMonth + 1, 0)).getUTCDate();
  const date = new Date(Date.UTC(targetYear, targetMonth, Math.min(day, lastDay)));
  return date.toISOString().slice(0, 10);
}

export function dueDateFor(
  firstDueDate: string,
  frequency: ScheduleFrequency,
  index: number,
): string {
  if (frequency === "MONTHLY") return addMonths(firstDueDate, index);
  if (frequency === "WEEKLY") return addDays(firstDueDate, index * 7);
  if (frequency === "DAILY") return addDays(firstDueDate, index);
  return firstDueDate;
}

/**
 * Parcela fixa da Tabela Price, arredondada meio-para-cima em centavos.
 * PMT = P * i / (1 - (1 + i)^-n)
 */
export function pricePaymentCents(
  principalCents: MoneyCents,
  monthlyRateBasisPoints: number,
  installmentCount: number,
): MoneyCents {
  if (monthlyRateBasisPoints === 0) {
    return roundHalfUp(principalCents, BigInt(installmentCount));
  }
  const rate = monthlyRateBasisPoints / 10_000;
  const factor = rate / (1 - Math.pow(1 + rate, -installmentCount));
  // Escala em micro-centavos para arredondar de forma determinística.
  const scaled = BigInt(Math.round(Number(principalCents) * factor * 1_000_000));
  return roundHalfUp(scaled, 1_000_000n);
}

export function buildInstallmentSchedule(input: ScheduleInput): ScheduledInstallment[] {
  const { principalCents, installmentCount, frequency } = input;
  if (principalCents <= 0n) throw new Error("O valor financiado deve ser positivo.");
  if (!Number.isSafeInteger(installmentCount) || installmentCount <= 0) {
    throw new Error("A quantidade de parcelas deve ser um inteiro positivo.");
  }
  if (frequency === "ONCE" && installmentCount !== 1) {
    throw new Error("Frequência ONCE exige uma parcela.");
  }
  const rateBp = input.financingMonthlyRateBasisPoints;
  if (rateBp > 0 && (input.amortizationMethod !== "PRICE" || frequency !== "MONTHLY")) {
    throw new Error("Juros de parcelamento exigem Tabela Price e frequência mensal.");
  }

  const schedule: ScheduledInstallment[] = [];

  if (rateBp === 0) {
    // Sem juros: divide o principal; o resto vai para a primeira parcela.
    const count = BigInt(installmentCount);
    const base = principalCents / count;
    const remainder = principalCents % count;
    let balance = principalCents;
    for (let index = 0; index < installmentCount; index += 1) {
      const amount = index === 0 ? base + remainder : base;
      balance -= amount;
      schedule.push({
        sequence: index + 1,
        dueDate: dueDateFor(input.firstDueDate, frequency, index),
        amountCents: amount,
        principalCents: amount,
        interestCents: 0n,
        balanceAfterCents: balance,
      });
    }
    return schedule;
  }

  const payment = pricePaymentCents(principalCents, rateBp, installmentCount);
  let balance = principalCents;
  for (let index = 0; index < installmentCount; index += 1) {
    const interest = roundHalfUp(balance * BigInt(rateBp), 10_000n);
    const isLast = index === installmentCount - 1;
    const principal = isLast ? balance : payment - interest;
    const amount = isLast ? balance + interest : payment;
    balance -= principal;
    schedule.push({
      sequence: index + 1,
      dueDate: dueDateFor(input.firstDueDate, frequency, index),
      amountCents: amount,
      principalCents: principal,
      interestCents: interest,
      balanceAfterCents: balance,
    });
  }
  return schedule;
}

export interface LateChargeInput {
  originalAmountCents: MoneyCents;
  dueDate: string;
  /** Data ISO yyyy-mm-dd do cálculo (pagamento ou emissão da segunda via). */
  referenceDate: string;
  terms: Pick<ChargeTerms, "lateFeeBasisPoints" | "lateInterestMonthlyBasisPoints" | "graceDays">;
}

export interface LateChargeResult {
  daysLate: number;
  lateFeeCents: MoneyCents;
  lateInterestCents: MoneyCents;
  totalCents: MoneyCents;
}

/**
 * Multa e mora sobre o valor original da parcela.
 * Dentro da carência não há encargos; depois dela, multa única e mora contam
 * desde o vencimento (dias corridos / 30, juros simples).
 */
export function calculateLateCharges(input: LateChargeInput): LateChargeResult {
  const due = Date.parse(`${input.dueDate}T00:00:00Z`);
  const reference = Date.parse(`${input.referenceDate}T00:00:00Z`);
  const daysLate = Math.max(0, Math.round((reference - due) / 86_400_000));
  if (daysLate === 0 || daysLate <= input.terms.graceDays) {
    return {
      daysLate,
      lateFeeCents: 0n,
      lateInterestCents: 0n,
      totalCents: input.originalAmountCents,
    };
  }
  const lateFee = roundHalfUp(
    input.originalAmountCents * BigInt(input.terms.lateFeeBasisPoints),
    10_000n,
  );
  const lateInterest = roundHalfUp(
    input.originalAmountCents *
      BigInt(input.terms.lateInterestMonthlyBasisPoints) *
      BigInt(daysLate),
    10_000n * 30n,
  );
  return {
    daysLate,
    lateFeeCents: lateFee,
    lateInterestCents: lateInterest,
    totalCents: input.originalAmountCents + lateFee + lateInterest,
  };
}
