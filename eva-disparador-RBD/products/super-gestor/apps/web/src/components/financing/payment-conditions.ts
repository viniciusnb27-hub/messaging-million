import {
  buildInstallmentSchedule,
  validateChargeTerms,
  type ChargeTerms,
  type ScheduleFrequency,
  type ScheduledInstallment,
} from "@yatta/domain";
import { currencyToCents } from "../../lib/asset-operations";
import { formatBasisPointsAsPercent, parsePercentToBasisPoints } from "./percent";
import type { SuggestedChargeTerms } from "./tenant-charge-terms";

export type PaymentMode = "CASH" | "INSTALLMENT";

/**
 * `sale`: venda (à vista ou parcelada, com juros do parcelamento).
 * `rental`: locação (só multa, mora e carência; juros do parcelamento sempre 0).
 */
export type PaymentConditionsVariant = "sale" | "rental";

/** Estado do formulário, exatamente como digitado (texto). */
export interface PaymentConditionsDraft {
  paymentMode: PaymentMode;
  downPayment: string;
  installmentCount: string;
  firstDueDate: string;
  financingMonthlyRate: string;
  lateFee: string;
  lateInterestMonthly: string;
  graceDays: string;
  earlyPaymentDiscount: string;
}

export const MAX_INSTALLMENTS = 120;
export const MAX_GRACE_DAYS = 90;
/** Mesmos limites de `validateChargeTerms` em @yatta/domain. */
export const MAX_FINANCING_RATE_BP = 2_000;
export const MAX_LATE_FEE_BP = 10_000;
export const MAX_LATE_INTEREST_BP = 2_000;
export const MAX_DISCOUNT_BP = 10_000;

/**
 * Rascunho inicial do formulário. `suggested` vem do tenant
 * (`suggestedChargeTerms`); sem sugestão, usa o padrão genérico de cada campo.
 * Tudo continua editável.
 */
export function defaultPaymentConditions(
  variant: PaymentConditionsVariant,
  suggested: Partial<SuggestedChargeTerms> = {},
): PaymentConditionsDraft {
  const percent = (value: number | undefined, fallback: string) =>
    value === undefined ? fallback : formatBasisPointsAsPercent(value);
  return {
    paymentMode: variant === "sale" ? "INSTALLMENT" : "CASH",
    downPayment: "",
    installmentCount: variant === "sale" ? "24" : "1",
    firstDueDate: "",
    financingMonthlyRate:
      variant === "sale" ? percent(suggested.financingMonthlyRateBasisPoints, "0") : "0",
    lateFee: percent(suggested.lateFeeBasisPoints, "2"),
    lateInterestMonthly: percent(suggested.lateInterestMonthlyBasisPoints, "1"),
    graceDays: suggested.graceDays === undefined ? "0" : String(suggested.graceDays),
    earlyPaymentDiscount:
      variant === "sale" ? percent(suggested.earlyPaymentDiscountBasisPoints, "0") : "0",
  };
}

function parseInteger(value: string, label: string, min: number, max: number): number {
  const normalized = value.trim();
  if (!/^\d+$/.test(normalized)) {
    throw new Error(`${label}: informe um número inteiro.`);
  }
  const parsed = Number.parseInt(normalized, 10);
  if (parsed < min || parsed > max) {
    throw new Error(`${label}: informe um valor entre ${min} e ${max}.`);
  }
  return parsed;
}

function optionalCents(value: string, label: string): bigint {
  if (!value.trim()) return 0n;
  try {
    return BigInt(currencyToCents(value));
  } catch {
    throw new Error(`${label}: valor monetário inválido.`);
  }
}

/** Converte o rascunho em `ChargeTerms` (contrato do docs/28, seção 2). */
export function resolveChargeTerms(
  draft: PaymentConditionsDraft,
  variant: PaymentConditionsVariant,
): ChargeTerms {
  const financingAllowed = variant === "sale" && draft.paymentMode === "INSTALLMENT";
  const financingMonthlyRateBasisPoints = financingAllowed
    ? parsePercentToBasisPoints(draft.financingMonthlyRate, {
        label: "Juros do parcelamento",
        maxBasisPoints: MAX_FINANCING_RATE_BP,
      })
    : 0;

  return validateChargeTerms({
    financingMonthlyRateBasisPoints,
    amortizationMethod: financingMonthlyRateBasisPoints > 0 ? "PRICE" : "LINEAR",
    lateFeeBasisPoints: parsePercentToBasisPoints(draft.lateFee, {
      label: "Multa",
      maxBasisPoints: MAX_LATE_FEE_BP,
    }),
    lateInterestMonthlyBasisPoints: parsePercentToBasisPoints(draft.lateInterestMonthly, {
      label: "Juros de mora",
      maxBasisPoints: MAX_LATE_INTEREST_BP,
    }),
    graceDays: draft.graceDays.trim()
      ? parseInteger(draft.graceDays, "Carência", 0, MAX_GRACE_DAYS)
      : 0,
    earlyPaymentDiscountBasisPoints:
      variant === "sale"
        ? parsePercentToBasisPoints(draft.earlyPaymentDiscount, {
            label: "Desconto até o vencimento",
            maxBasisPoints: MAX_DISCOUNT_BP,
          })
        : 0,
  });
}

export interface SalePaymentPlan {
  saleMode: PaymentMode;
  salePriceCents: bigint;
  downPaymentCents: bigint;
  principalCents: bigint;
  installmentCount: number;
  firstDueDate: string;
  frequency: ScheduleFrequency;
  terms: ChargeTerms;
}

/** Plano completo da venda. Lança erro em português quando algo está inválido. */
export function resolveSalePaymentPlan(
  draft: PaymentConditionsDraft,
  salePriceText: string,
): SalePaymentPlan {
  if (!salePriceText.trim()) throw new Error("Informe o preço da venda.");
  const salePriceCents = optionalCents(salePriceText, "Preço da venda");
  if (salePriceCents <= 0n) throw new Error("O preço da venda deve ser maior que zero.");
  if (!/^\d{4}-\d{2}-\d{2}$/.test(draft.firstDueDate)) {
    throw new Error(
      draft.paymentMode === "CASH"
        ? "Informe a data do pagamento."
        : "Informe a data da primeira parcela.",
    );
  }

  const terms = resolveChargeTerms(draft, "sale");

  if (draft.paymentMode === "CASH") {
    return {
      saleMode: "CASH",
      salePriceCents,
      downPaymentCents: 0n,
      principalCents: salePriceCents,
      installmentCount: 1,
      firstDueDate: draft.firstDueDate,
      frequency: "ONCE",
      terms,
    };
  }

  const downPaymentCents = optionalCents(draft.downPayment, "Entrada");
  const principalCents = salePriceCents - downPaymentCents;
  if (principalCents <= 0n) {
    throw new Error("A entrada deve ser menor que o preço da venda.");
  }
  return {
    saleMode: "INSTALLMENT",
    salePriceCents,
    downPaymentCents,
    principalCents,
    installmentCount: parseInteger(
      draft.installmentCount,
      "Número de parcelas",
      1,
      MAX_INSTALLMENTS,
    ),
    firstDueDate: draft.firstDueDate,
    frequency: "MONTHLY",
    terms,
  };
}

export interface InstallmentPreviewSummary {
  /** Valor da parcela regular (a 1ª ou a última podem ter ajuste de centavos). */
  installmentAmountCents: bigint;
  downPaymentCents: bigint;
  principalCents: bigint;
  totalPaidCents: bigint;
  totalInterestCents: bigint;
  hasRoundingAdjustment: boolean;
}

export type InstallmentPreview =
  | {
      status: "ready";
      plan: SalePaymentPlan;
      schedule: ScheduledInstallment[];
      summary: InstallmentPreviewSummary;
    }
  | { status: "invalid"; message: string };

export function buildInstallmentPreview(
  draft: PaymentConditionsDraft,
  salePriceText: string,
): InstallmentPreview {
  let plan: SalePaymentPlan;
  let schedule: ScheduledInstallment[];
  try {
    plan = resolveSalePaymentPlan(draft, salePriceText);
    schedule = buildInstallmentSchedule({
      principalCents: plan.principalCents,
      installmentCount: plan.installmentCount,
      firstDueDate: plan.firstDueDate,
      frequency: plan.frequency,
      financingMonthlyRateBasisPoints: plan.terms.financingMonthlyRateBasisPoints,
      amortizationMethod: plan.terms.amortizationMethod,
    });
  } catch (error) {
    return {
      status: "invalid",
      message: error instanceof Error ? error.message : "Condições de pagamento inválidas.",
    };
  }

  const installmentsTotal = schedule.reduce((sum, item) => sum + item.amountCents, 0n);
  const totalInterestCents = schedule.reduce((sum, item) => sum + item.interestCents, 0n);
  const regular = schedule[1] ?? schedule[0];
  return {
    status: "ready",
    plan,
    schedule,
    summary: {
      installmentAmountCents: regular?.amountCents ?? 0n,
      downPaymentCents: plan.downPaymentCents,
      principalCents: plan.principalCents,
      totalPaidCents: plan.downPaymentCents + installmentsTotal,
      totalInterestCents,
      hasRoundingAdjustment: schedule.some((item) => item.amountCents !== regular?.amountCents),
    },
  };
}
