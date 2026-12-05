import {
  buildInstallmentSchedule,
  dueDateFor,
  validateChargeTerms,
  type ChargeTerms,
  type ScheduleFrequency,
  type ScheduledInstallment,
} from "@yatta/domain";
import { currencyToCents } from "../../lib/asset-operations";
import type { ChargeCategory, ReceivablePlanSummary } from "../../lib/receivable-operations";
import { formatBasisPointsAsPercent, parsePercentToBasisPoints } from "../financing/percent";

/** Limites iguais aos do SQL (202610170011) e de validateChargeTerms. */
export const MAX_STANDALONE_INSTALLMENTS = 24;
export const MAX_RENEGOTIATION_INSTALLMENTS = 120;

const ISO_DATE = /^\d{4}-\d{2}-\d{2}$/;

/** Data local de hoje em yyyy-mm-dd. */
export function todayIso(now: Date = new Date()): string {
  const local = new Date(now.getTime() - now.getTimezoneOffset() * 60_000);
  return local.toISOString().slice(0, 10);
}

export function addDaysIso(iso: string, days: number): string {
  return dueDateFor(iso, "DAILY", days);
}

/** 123456n -> "1.234,56" (formato aceito por currencyToCents). */
export function centsToInput(value: bigint): string {
  const absolute = value < 0n ? -value : value;
  const integer = (absolute / 100n).toString().replace(/\B(?=(\d{3})+(?!\d))/g, ".");
  return `${integer},${String(absolute % 100n).padStart(2, "0")}`;
}

function parseCents(value: string, label: string): bigint {
  if (!value.trim()) throw new Error(`${label}: informe um valor.`);
  let cents: bigint;
  try {
    cents = BigInt(currencyToCents(value));
  } catch {
    throw new Error(`${label}: valor monetário inválido.`);
  }
  if (cents <= 0n) throw new Error(`${label}: deve ser maior que zero.`);
  return cents;
}

function parseInteger(value: string, label: string, min: number, max: number): number {
  const normalized = value.trim();
  if (!/^\d+$/.test(normalized)) throw new Error(`${label}: informe um número inteiro.`);
  const parsed = Number.parseInt(normalized, 10);
  if (parsed < min || parsed > max) {
    throw new Error(`${label}: informe um valor entre ${min} e ${max}.`);
  }
  return parsed;
}

function parseDate(value: string, label: string): string {
  if (!ISO_DATE.test(value)) throw new Error(`Informe ${label}.`);
  return value;
}

export interface LateTermsDraft {
  lateFee: string;
  lateInterestMonthly: string;
  graceDays: string;
}

function resolveTerms(
  draft: LateTermsDraft & { financingMonthlyRate?: string; earlyPaymentDiscount?: string },
): ChargeTerms {
  const financingMonthlyRateBasisPoints = parsePercentToBasisPoints(
    draft.financingMonthlyRate ?? "0",
    { label: "Juros do parcelamento", maxBasisPoints: 2_000 },
  );
  return validateChargeTerms({
    financingMonthlyRateBasisPoints,
    amortizationMethod: financingMonthlyRateBasisPoints > 0 ? "PRICE" : "LINEAR",
    lateFeeBasisPoints: parsePercentToBasisPoints(draft.lateFee, {
      label: "Multa",
      maxBasisPoints: 10_000,
    }),
    lateInterestMonthlyBasisPoints: parsePercentToBasisPoints(draft.lateInterestMonthly, {
      label: "Juros de mora",
      maxBasisPoints: 2_000,
    }),
    graceDays: draft.graceDays.trim() ? parseInteger(draft.graceDays, "Carência", 0, 90) : 0,
    earlyPaymentDiscountBasisPoints: parsePercentToBasisPoints(draft.earlyPaymentDiscount ?? "0", {
      label: "Desconto até o vencimento",
      maxBasisPoints: 10_000,
    }),
  });
}

function termsPayload(terms: ChargeTerms) {
  return {
    financingMonthlyRateBasisPoints: terms.financingMonthlyRateBasisPoints,
    amortizationMethod: terms.amortizationMethod,
    lateFeeBasisPoints: terms.lateFeeBasisPoints,
    lateInterestMonthlyBasisPoints: terms.lateInterestMonthlyBasisPoints,
    graceDays: terms.graceDays,
    earlyPaymentDiscountBasisPoints: terms.earlyPaymentDiscountBasisPoints,
  };
}

// ---------------------------------------------------------------------------
// Cobrança avulsa
// ---------------------------------------------------------------------------

export interface StandaloneChargeDraft extends LateTermsDraft {
  counterpartyId: string;
  agreementId: string;
  assetId: string;
  category: ChargeCategory;
  description: string;
  reference: string;
  amount: string;
  dueDate: string;
  installmentCount: string;
  frequency: "MONTHLY" | "WEEKLY";
}

/** Padrões sugeridos do docs/29 (cobrança avulsa: 2% de multa, 1% a.m. de mora). */
export function defaultStandaloneDraft(today = todayIso()): StandaloneChargeDraft {
  return {
    counterpartyId: "",
    agreementId: "",
    assetId: "",
    category: "TRAFFIC_FINE",
    description: "",
    reference: "",
    amount: "",
    dueDate: addDaysIso(today, 7),
    installmentCount: "1",
    frequency: "MONTHLY",
    lateFee: "2",
    lateInterestMonthly: "1",
    graceDays: "0",
  };
}

export interface StandaloneChargePlan {
  payload: Record<string, unknown>;
  schedule: ScheduledInstallment[];
  terms: ChargeTerms;
}

export function resolveStandaloneCharge(draft: StandaloneChargeDraft): StandaloneChargePlan {
  if (!draft.counterpartyId) throw new Error("Selecione o cliente.");
  const description = draft.description.trim();
  if (description.length < 3) throw new Error("Descreva a cobrança.");
  if (description.length > 500) throw new Error("A descrição deve ter até 500 caracteres.");
  const amountCents = parseCents(draft.amount, "Valor da cobrança");
  const dueDate = parseDate(draft.dueDate, "o vencimento");
  const installmentCount = parseInteger(
    draft.installmentCount,
    "Parcelas",
    1,
    MAX_STANDALONE_INSTALLMENTS,
  );
  if (amountCents < BigInt(installmentCount)) {
    throw new Error("O valor é menor que a quantidade de parcelas.");
  }
  const terms = resolveTerms(draft);
  const frequency: ScheduleFrequency = installmentCount === 1 ? "ONCE" : draft.frequency;
  const schedule = buildInstallmentSchedule({
    principalCents: amountCents,
    installmentCount,
    firstDueDate: dueDate,
    frequency,
    financingMonthlyRateBasisPoints: 0,
    amortizationMethod: "LINEAR",
  });

  return {
    terms,
    schedule,
    payload: {
      counterpartyId: draft.counterpartyId,
      ...(draft.agreementId ? { agreementId: draft.agreementId } : {}),
      ...(draft.assetId ? { assetId: draft.assetId } : {}),
      category: draft.category,
      description,
      ...(draft.reference.trim() ? { reference: draft.reference.trim() } : {}),
      amountCents: amountCents.toString(),
      dueDate,
      installmentCount,
      frequency,
      lateFeeBasisPoints: terms.lateFeeBasisPoints,
      lateInterestMonthlyBasisPoints: terms.lateInterestMonthlyBasisPoints,
      graceDays: terms.graceDays,
      earlyPaymentDiscountBasisPoints: 0,
    },
  };
}

// ---------------------------------------------------------------------------
// Renegociação
// ---------------------------------------------------------------------------

export interface RenegotiationDraft extends LateTermsDraft {
  principal: string;
  installmentCount: string;
  firstDueDate: string;
  frequency: "MONTHLY" | "WEEKLY";
  financingMonthlyRate: string;
  earlyPaymentDiscount: string;
  reason: string;
}

/** Pré-preenche com o saldo atualizado e os termos vigentes do cronograma. */
export function defaultRenegotiationDraft(
  plan: ReceivablePlanSummary,
  today = todayIso(),
): RenegotiationDraft {
  const balance =
    plan.updatedBalanceCents > plan.openBalanceCents
      ? plan.updatedBalanceCents
      : plan.openBalanceCents;
  return {
    principal: balance > 0n ? centsToInput(balance) : "",
    installmentCount: String(Math.max(1, plan.openInstallments)),
    firstDueDate: addDaysIso(today, 30),
    frequency: "MONTHLY",
    financingMonthlyRate: formatBasisPointsAsPercent(plan.financingMonthlyRateBasisPoints),
    lateFee: formatBasisPointsAsPercent(plan.lateFeeBasisPoints),
    lateInterestMonthly: formatBasisPointsAsPercent(plan.lateInterestMonthlyBasisPoints),
    graceDays: String(plan.graceDays),
    earlyPaymentDiscount: formatBasisPointsAsPercent(plan.earlyPaymentDiscountBasisPoints),
    reason: "",
  };
}

export interface RenegotiationPlan {
  payload: Record<string, unknown>;
  schedule: ScheduledInstallment[];
  terms: ChargeTerms;
  principalCents: bigint;
  totalCents: bigint;
  totalInterestCents: bigint;
}

/** Prévia com buildInstallmentSchedule e corpo da ação `renegotiate-agreement`. */
export function resolveRenegotiation(
  draft: RenegotiationDraft,
  today = todayIso(),
): RenegotiationPlan {
  const principalCents = parseCents(draft.principal, "Valor renegociado");
  const installmentCount = parseInteger(
    draft.installmentCount,
    "Parcelas",
    1,
    MAX_RENEGOTIATION_INSTALLMENTS,
  );
  const firstDueDate = parseDate(draft.firstDueDate, "o primeiro vencimento");
  if (firstDueDate < today) {
    throw new Error("O primeiro vencimento não pode estar no passado.");
  }
  const terms = resolveTerms(draft);
  const frequency: ScheduleFrequency = installmentCount === 1 ? "ONCE" : draft.frequency;
  if (terms.financingMonthlyRateBasisPoints > 0 && frequency === "WEEKLY") {
    throw new Error("Juros de parcelamento exigem parcelas mensais.");
  }
  const schedule = buildInstallmentSchedule({
    principalCents,
    installmentCount,
    firstDueDate,
    frequency,
    financingMonthlyRateBasisPoints: terms.financingMonthlyRateBasisPoints,
    amortizationMethod: terms.amortizationMethod,
  });
  const totalCents = schedule.reduce((sum, item) => sum + item.amountCents, 0n);
  const totalInterestCents = schedule.reduce((sum, item) => sum + item.interestCents, 0n);

  return {
    terms,
    schedule,
    principalCents,
    totalCents,
    totalInterestCents,
    payload: {
      principalCents: principalCents.toString(),
      installmentCount,
      firstDueDate,
      frequency,
      ...termsPayload(terms),
      ...(draft.reason.trim() ? { reason: draft.reason.trim() } : {}),
    },
  };
}
