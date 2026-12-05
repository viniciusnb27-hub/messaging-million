import { addMoney, percentageOf } from "./money.js";
import { calculateLateCharges, type LateChargeResult } from "./financing.js";
import type { MoneyCents } from "./types.js";

export const BILLING_PLAN_KINDS = [
  "ONE_TIME",
  "FIXED_INSTALLMENTS",
  "RECURRING",
  "HYBRID",
  "USAGE_BASED",
] as const;
export type BillingPlanKind = (typeof BILLING_PLAN_KINDS)[number];

export const BILLING_COMPONENT_KINDS = [
  "PRINCIPAL",
  "DOWN_PAYMENT",
  "INSTALLMENT",
  "RECURRING_FEE",
  "USAGE",
  "LATE_FEE",
  "INTEREST",
  "CORRECTION",
  "DISCOUNT",
  "CREDIT",
  "OTHER",
] as const;
export type BillingComponentKind = (typeof BILLING_COMPONENT_KINDS)[number];

export interface BillingComponentDefinition {
  code: string;
  kind: BillingComponentKind;
  label: string;
  amountCents?: MoneyCents;
  basisPoints?: number;
  quantity?: number;
  frequency?: "ONCE" | "DAILY" | "WEEKLY" | "MONTHLY" | "YEARLY";
  startsAt?: string;
  endsAt?: string;
  priority: number;
  taxable?: boolean;
  metadata?: Record<string, unknown>;
}

export interface BillingAgreementDefinition {
  kind: BillingPlanKind;
  currency: "BRL";
  startsAt: string;
  endsAt?: string;
  firstDueDate: string;
  installmentCount?: number;
  dueDay?: number;
  components: BillingComponentDefinition[];
  lateFeeBasisPoints: number;
  dailyInterestBasisPoints: number;
  graceDays: number;
  earlySettlementDiscountBasisPoints?: number;
  metadata?: Record<string, unknown>;
}

export interface BillingObligationDraft {
  sequence: number;
  dueDate: string;
  periodStart?: string;
  periodEnd?: string;
  componentCode: string;
  componentKind: BillingComponentKind;
  description: string;
  originalAmountCents: MoneyCents;
  metadata: Record<string, unknown>;
}

function dateOnly(value: string): Date {
  if (!/^\d{4}-\d{2}-\d{2}$/.test(value)) throw new Error(`Invalid date: ${value}.`);
  const result = new Date(`${value}T00:00:00.000Z`);
  if (Number.isNaN(result.getTime())) throw new Error(`Invalid date: ${value}.`);
  return result;
}

function formatDate(value: Date): string {
  return value.toISOString().slice(0, 10);
}

function addFrequency(
  value: string,
  frequency: NonNullable<BillingComponentDefinition["frequency"]>,
  periods: number,
): string {
  const date = dateOnly(value);
  if (frequency === "ONCE") return value;
  if (frequency === "DAILY") date.setUTCDate(date.getUTCDate() + periods);
  if (frequency === "WEEKLY") date.setUTCDate(date.getUTCDate() + periods * 7);
  if (frequency === "YEARLY") {
    const day = date.getUTCDate();
    const month = date.getUTCMonth();
    date.setUTCDate(1);
    date.setUTCFullYear(date.getUTCFullYear() + periods);
    date.setUTCMonth(month);
    const last = new Date(Date.UTC(date.getUTCFullYear(), month + 1, 0)).getUTCDate();
    date.setUTCDate(Math.min(day, last));
  }
  if (frequency === "MONTHLY") {
    const day = date.getUTCDate();
    date.setUTCDate(1);
    date.setUTCMonth(date.getUTCMonth() + periods);
    const last = new Date(Date.UTC(date.getUTCFullYear(), date.getUTCMonth() + 1, 0)).getUTCDate();
    date.setUTCDate(Math.min(day, last));
  }
  return formatDate(date);
}

function validateAgreement(definition: BillingAgreementDefinition): void {
  dateOnly(definition.startsAt);
  dateOnly(definition.firstDueDate);
  if (definition.endsAt) dateOnly(definition.endsAt);
  if (definition.dueDay !== undefined && (definition.dueDay < 1 || definition.dueDay > 28)) {
    throw new Error("dueDay must be between 1 and 28.");
  }
  for (const value of [
    definition.lateFeeBasisPoints,
    definition.dailyInterestBasisPoints,
    definition.graceDays,
    definition.earlySettlementDiscountBasisPoints ?? 0,
  ]) {
    if (!Number.isSafeInteger(value) || value < 0) {
      throw new Error("Billing term values must be non-negative integers.");
    }
  }
  if (
    definition.kind === "FIXED_INSTALLMENTS" &&
    (!definition.installmentCount || definition.installmentCount < 1)
  ) {
    throw new Error("FIXED_INSTALLMENTS requires installmentCount.");
  }
  if (definition.components.length === 0)
    throw new Error("At least one billing component is required.");
  const codes = new Set<string>();
  for (const component of definition.components) {
    if (codes.has(component.code))
      throw new Error(`Duplicate billing component: ${component.code}.`);
    codes.add(component.code);
    if (!Number.isSafeInteger(component.priority))
      throw new Error("Component priority must be an integer.");
    if (component.amountCents !== undefined && component.amountCents < 0n) {
      throw new Error("Component amount cannot be negative.");
    }
    if (
      component.quantity !== undefined &&
      (!Number.isSafeInteger(component.quantity) || component.quantity < 0)
    ) {
      throw new Error("Component quantity must be a non-negative integer.");
    }
  }
}

export function generateBillingObligations(
  definition: BillingAgreementDefinition,
  throughDate: string,
): BillingObligationDraft[] {
  validateAgreement(definition);
  const horizon = dateOnly(throughDate);
  const end = definition.endsAt ? dateOnly(definition.endsAt) : horizon;
  const effectiveEnd = end.getTime() < horizon.getTime() ? end : horizon;
  const drafts: BillingObligationDraft[] = [];
  let globalSequence = 1;

  for (const component of [...definition.components].sort((a, b) => a.priority - b.priority)) {
    const frequency = component.frequency ?? "ONCE";
    const quantity = component.quantity ?? 1;
    const amount = (component.amountCents ?? 0n) * BigInt(quantity);
    const negative = component.kind === "DISCOUNT" || component.kind === "CREDIT";
    const signed = negative ? -amount : amount;
    const first = component.startsAt ?? definition.firstDueDate;

    let count = 1;
    if (frequency !== "ONCE") {
      if (definition.installmentCount && definition.kind === "FIXED_INSTALLMENTS") {
        count = definition.installmentCount;
      } else {
        count = 0;
        let cursor = first;
        while (dateOnly(cursor).getTime() <= effectiveEnd.getTime() && count < 1200) {
          count += 1;
          cursor = addFrequency(first, frequency, count);
        }
      }
    }

    for (let index = 0; index < count; index += 1) {
      const dueDate = addFrequency(first, frequency, index);
      if (dateOnly(dueDate).getTime() > effectiveEnd.getTime()) break;
      drafts.push({
        sequence: globalSequence++,
        dueDate,
        componentCode: component.code,
        componentKind: component.kind,
        description: component.label,
        originalAmountCents: signed,
        metadata: {
          componentPriority: component.priority,
          frequency,
          quantity,
          componentMetadata: component.metadata ?? {},
        },
      });
    }
  }

  return drafts.sort((a, b) =>
    a.dueDate === b.dueDate ? a.sequence - b.sequence : a.dueDate.localeCompare(b.dueDate),
  );
}

export interface PaymentWaterfallItem {
  obligationId: string;
  dueDate: string;
  outstandingCents: MoneyCents;
  priority: number;
}

export interface PaymentAllocationDraft {
  obligationId: string;
  amountCents: MoneyCents;
}

export function allocatePaymentWaterfall(
  paymentAmountCents: MoneyCents,
  obligations: readonly PaymentWaterfallItem[],
): { allocations: PaymentAllocationDraft[]; unallocatedCents: MoneyCents } {
  if (paymentAmountCents <= 0n) throw new Error("Payment amount must be positive.");
  let remaining = paymentAmountCents;
  const allocations: PaymentAllocationDraft[] = [];
  const ordered = [...obligations]
    .filter((item) => item.outstandingCents > 0n)
    .sort((a, b) =>
      a.priority === b.priority ? a.dueDate.localeCompare(b.dueDate) : a.priority - b.priority,
    );

  for (const obligation of ordered) {
    if (remaining === 0n) break;
    const amount =
      remaining < obligation.outstandingCents ? remaining : obligation.outstandingCents;
    allocations.push({ obligationId: obligation.obligationId, amountCents: amount });
    remaining -= amount;
  }

  return { allocations, unallocatedCents: remaining };
}

export interface SettlementObligation {
  obligationId: string;
  dueDate: string;
  principalOutstandingCents: MoneyCents;
  accruedFeeCents: MoneyCents;
  accruedInterestCents: MoneyCents;
  correctionCents: MoneyCents;
}

export function calculateSettlementQuote(input: {
  obligations: readonly SettlementObligation[];
  discountBasisPoints: number;
  expiresAt: string;
}): {
  principalCents: MoneyCents;
  additionsCents: MoneyCents;
  discountCents: MoneyCents;
  totalCents: MoneyCents;
  expiresAt: string;
  lines: Array<SettlementObligation & { totalBeforeDiscountCents: MoneyCents }>;
} {
  if (
    !Number.isSafeInteger(input.discountBasisPoints) ||
    input.discountBasisPoints < 0 ||
    input.discountBasisPoints > 10_000
  ) {
    throw new Error("Settlement discount must be between 0 and 10000 basis points.");
  }
  const lines = input.obligations.map((item) => ({
    ...item,
    totalBeforeDiscountCents: addMoney([
      item.principalOutstandingCents,
      item.accruedFeeCents,
      item.accruedInterestCents,
      item.correctionCents,
    ]),
  }));
  const principalCents = addMoney(lines.map((line) => line.principalOutstandingCents));
  const additionsCents = addMoney(
    lines.map((line) => line.accruedFeeCents + line.accruedInterestCents + line.correctionCents),
  );
  const discountCents = percentageOf(principalCents, input.discountBasisPoints);
  const totalCents = addMoney([principalCents, additionsCents, -discountCents]);
  return {
    principalCents,
    additionsCents,
    discountCents,
    totalCents: totalCents > 0n ? totalCents : 0n,
    expiresAt: input.expiresAt,
    lines,
  };
}

// ---------------------------------------------------------------------------
// Mensalidade de plano (Cruzeiro do Sul): espelho das regras do banco
// (migrations 202610200040 e 202610200030). Valor ausente, texto
// "PENDENTE_CLIENTE" ou "EXEMPLO_ILUSTRATIVO" vale como não configurado.
// ---------------------------------------------------------------------------

/** Multa de mora máxima: 2% da prestação (CDC, art. 52, § 1º). */
export const PLAN_LATE_FEE_MAX_BASIS_POINTS = 200;

export interface PlanLateTerms {
  lateFeeBasisPoints: number;
  lateInterestMonthlyBasisPoints: number;
  /** Tolerância: dias depois do vencimento sem multa nem juros (sentido do Flow). */
  graceDays: number;
  source: "PLAN_RULES" | "PENDENTE_CLIENTE";
}

/** Inteiro do planRules; marcador de pendência, texto ou ausente = undefined. */
export function planRuleInteger(value: unknown): number | undefined {
  return typeof value === "number" && Number.isInteger(value) ? value : undefined;
}

function nonNegative(value: number | undefined): number {
  return value === undefined || value < 0 ? 0 : value;
}

/** Igual a app.plan_late_terms: pendente = 0; multa limitada a 2%. */
export function normalizePlanLateTerms(lateCharges: unknown): PlanLateTerms {
  const rules = (lateCharges && typeof lateCharges === "object" ? lateCharges : {}) as Record<
    string,
    unknown
  >;
  const limits = (
    rules.legalLimits && typeof rules.legalLimits === "object" ? rules.legalLimits : {}
  ) as Record<string, unknown>;
  const fee = planRuleInteger(rules.lateFeeBasisPoints);
  const monthly = planRuleInteger(rules.lateInterestMonthlyBasisPoints);
  const grace = planRuleInteger(rules.graceDays);
  const max = Math.min(
    planRuleInteger(limits.lateFeeBasisPointsMax) ?? PLAN_LATE_FEE_MAX_BASIS_POINTS,
    PLAN_LATE_FEE_MAX_BASIS_POINTS,
  );
  return {
    lateFeeBasisPoints: Math.min(nonNegative(fee), max),
    lateInterestMonthlyBasisPoints: nonNegative(monthly),
    graceDays: nonNegative(grace),
    source:
      fee === undefined && monthly === undefined && grace === undefined
        ? "PENDENTE_CLIENTE"
        : "PLAN_RULES",
  };
}

/** Multa e juros da mensalidade numa data (mesmo cálculo de app.calculate_late_charges). */
export function calculatePlanLateCharges(
  outstandingCents: MoneyCents,
  dueDate: string,
  referenceDate: string,
  terms: PlanLateTerms,
): LateChargeResult {
  return calculateLateCharges({
    originalAmountCents: outstandingCents,
    dueDate,
    referenceDate,
    terms,
  });
}

/**
 * Data de aniversário do ciclo de reajuste (igual a app.plan_adjustment_anniversary):
 * nunca antes de 12 meses do início. month = número do mês (1 a 12) ou
 * "CONTRACT_ANNIVERSARY" (padrão).
 */
export function planAdjustmentAnniversary(
  contractStart: string,
  month: unknown,
  cycle: number,
): string {
  if (!Number.isSafeInteger(cycle) || cycle < 1) throw new Error("cycle must be >= 1.");
  const first = addFrequency(contractStart, "MONTHLY", 12);
  const fixedMonth = planRuleInteger(month);
  if (fixedMonth !== undefined && fixedMonth >= 1 && fixedMonth <= 12) {
    const firstDate = dateOnly(first);
    let year = firstDate.getUTCFullYear();
    let candidate = `${year}-${String(fixedMonth).padStart(2, "0")}-01`;
    if (candidate < first) {
      year += 1;
      candidate = `${year}-${String(fixedMonth).padStart(2, "0")}-01`;
    }
    return addFrequency(candidate, "YEARLY", cycle - 1);
  }
  return addFrequency(contractStart, "MONTHLY", 12 * cycle);
}

/** Data em que o reajuste vale: o aniversário, ou depois dos dias de aviso se o aviso atrasou. */
export function planAdjustmentEffectiveDate(
  anniversary: string,
  notifiedOn: string,
  noticeDays: number,
): string {
  if (!Number.isSafeInteger(noticeDays) || noticeDays < 0) {
    throw new Error("noticeDays must be a non-negative integer.");
  }
  const earliest = addFrequency(notifiedOn, "DAILY", noticeDays);
  return earliest > anniversary ? earliest : anniversary;
}

/** Valor reajustado (arredondamento meio para cima, como app.round_half_up_div). */
export function applyPlanAdjustment(amountCents: MoneyCents, rateBasisPoints: number): MoneyCents {
  if (!Number.isSafeInteger(rateBasisPoints)) throw new Error("rate must be an integer.");
  const numerator = amountCents * BigInt(10_000 + rateBasisPoints);
  const quotient = numerator / 10_000n;
  const remainder = numerator % 10_000n;
  return remainder * 2n >= 10_000n ? quotient + 1n : quotient;
}

/** Taxa usada: índice negativo só baixa o preço com negativeIndex = "APPLY". */
export function effectiveAdjustmentRate(rateBasisPoints: number, negativeIndex: unknown): number {
  return rateBasisPoints < 0 && negativeIndex !== "APPLY" ? 0 : rateBasisPoints;
}
