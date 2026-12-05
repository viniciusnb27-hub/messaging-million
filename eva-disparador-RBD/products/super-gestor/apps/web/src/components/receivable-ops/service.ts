import { buildInstallmentSchedule, dueDateFor } from "@yatta/domain";
import {
  calculateEarlyPayoff,
  type EarlyPayoffMode,
  type EarlyPayoffQuote,
} from "../../lib/early-payoff";
import { env } from "../../lib/env";
import {
  invokeReceivableOperation,
  loadReceivableInstallments,
  loadReceivablePlans,
  parseQuote,
  type ReceivableInstallmentRow,
  type ReceivablePlanSummary,
} from "../../lib/receivable-operations";
import { todayIso } from "./drafts";

/**
 * Acesso a dados das operações de recebíveis. Em modo mock (`env.useMocks`)
 * usa contratos fictícios e o mesmo cálculo de quitação do SQL
 * (`calculateEarlyPayoff`), sem chamar a Edge Function.
 */

interface MockPlan {
  plan: ReceivablePlanSummary;
  installments: ReceivableInstallmentRow[];
}

function mockSale(
  id: string,
  number: string,
  customer: string,
  vehicle: string,
  principalCents: bigint,
  count: number,
  rateBasisPoints: number,
  monthsAgo: number,
  today: string,
): MockPlan {
  const firstDueDate = dueDateFor(dueDateFor(today, "DAILY", 10), "MONTHLY", -monthsAgo);
  const schedule = buildInstallmentSchedule({
    principalCents,
    installmentCount: count,
    firstDueDate,
    frequency: "MONTHLY",
    financingMonthlyRateBasisPoints: rateBasisPoints,
    amortizationMethod: rateBasisPoints > 0 ? "PRICE" : "LINEAR",
  });
  // Parcelas já vencidas ficam pagas, menos a mais recente, que fica em atraso.
  const pastDue = schedule.filter((item) => item.dueDate < today).length;
  const installments = schedule.map<ReceivableInstallmentRow>((item) => {
    const isPast = item.dueDate < today;
    const overdue = isPast && item.sequence === pastDue;
    return {
      id: `${id}-installment-${item.sequence}`,
      planId: id,
      sequence: item.sequence,
      dueDate: item.dueDate,
      amountCents: item.amountCents,
      paidCents: isPast && !overdue ? item.amountCents : 0n,
      status: overdue ? "OVERDUE" : isPast ? "PAID" : "OPEN",
      kind: "REGULAR",
    };
  });
  const open = installments.filter((item) => item.status !== "PAID");
  const openBalance = open.reduce((sum, item) => sum + item.amountCents - item.paidCents, 0n);
  return {
    installments,
    plan: {
      id,
      scheduleType: "VEHICLE_SALE",
      status: "ACTIVE",
      agreementId: `${id}-agreement`,
      agreementNumber: number,
      agreementType: "VEHICLE_SALE",
      counterpartyId: "counterparty-1",
      customer,
      assetId: "asset-vehicle-1",
      assetName: vehicle,
      chargeCategory: null,
      description: null,
      principalCents,
      installmentCount: count,
      financingMonthlyRateBasisPoints: rateBasisPoints,
      lateFeeBasisPoints: 200,
      lateInterestMonthlyBasisPoints: 100,
      graceDays: 0,
      earlyPaymentDiscountBasisPoints: 0,
      openInstallments: open.length,
      overdueInstallments: open.filter((item) => item.status === "OVERDUE").length,
      openBalanceCents: openBalance,
      // Mock: multa de 2% sobre a parcela em atraso para ilustrar o saldo atualizado.
      updatedBalanceCents:
        openBalance +
        open
          .filter((item) => item.status === "OVERDUE")
          .reduce((sum, item) => sum + (item.amountCents * 200n) / 10_000n, 0n),
      nextDueDate: open[0]?.dueDate ?? null,
    },
  };
}

let mockCache: { day: string; plans: MockPlan[] } | null = null;

function mockPlans(): MockPlan[] {
  const today = todayIso();
  if (mockCache?.day === today) return mockCache.plans;
  const sale = mockSale(
    "plan-sale-151",
    "VDA-000151",
    "Carlos Almeida",
    "Chevrolet Onix 1.0 2022",
    3_400_000n,
    24,
    199,
    4,
    today,
  );
  const second = mockSale(
    "plan-sale-162",
    "VDA-000162",
    "Juliana Prado",
    "Fiat Argo 1.3 2021",
    4_200_000n,
    12,
    249,
    0,
    today,
  );
  second.plan.counterpartyId = "counterparty-3";
  second.plan.assetId = "asset-vehicle-2";
  const fineDue = dueDateFor(today, "DAILY", 5);
  const fine: MockPlan = {
    installments: [
      {
        id: "plan-fine-1-installment-1",
        planId: "plan-fine-1",
        sequence: 1,
        dueDate: fineDue,
        amountCents: 29_347n,
        paidCents: 0n,
        status: "OPEN",
        kind: "REGULAR",
      },
    ],
    plan: {
      ...sale.plan,
      id: "plan-fine-1",
      scheduleType: "STANDALONE_CHARGE",
      agreementId: null,
      agreementNumber: null,
      agreementType: null,
      chargeCategory: "TRAFFIC_FINE",
      description: "Multa de trânsito AIT 4471 (demo)",
      principalCents: 29_347n,
      installmentCount: 1,
      financingMonthlyRateBasisPoints: 0,
      openInstallments: 1,
      overdueInstallments: 0,
      openBalanceCents: 29_347n,
      updatedBalanceCents: 29_347n,
      nextDueDate: fineDue,
    },
  };
  mockCache = { day: today, plans: [sale, second, fine] };
  return mockCache.plans;
}

const delay = () => new Promise((resolve) => window.setTimeout(resolve, 200));

export async function fetchPlans(): Promise<ReceivablePlanSummary[]> {
  if (env.useMocks) {
    await delay();
    return mockPlans().map((item) => item.plan);
  }
  return loadReceivablePlans();
}

export async function fetchInstallments(planId: string): Promise<ReceivableInstallmentRow[]> {
  if (env.useMocks) {
    await delay();
    return mockPlans().find((item) => item.plan.id === planId)?.installments ?? [];
  }
  return loadReceivableInstallments(planId);
}

export interface EarlyPayoffRequest {
  receivablePlanId: string;
  asOfDate: string;
  mode: EarlyPayoffMode;
  installmentCount?: number;
}

export async function quoteEarlyPayoff(
  tenantSlug: string,
  request: EarlyPayoffRequest,
): Promise<EarlyPayoffQuote> {
  if (env.useMocks) {
    await delay();
    const mock = mockPlans().find((item) => item.plan.id === request.receivablePlanId);
    if (!mock) throw new Error("Cronograma do recebível não encontrado.");
    return calculateEarlyPayoff({
      asOfDate: request.asOfDate,
      monthlyRateBasisPoints: mock.plan.financingMonthlyRateBasisPoints,
      installments: mock.installments.map((item) => ({
        id: item.id,
        sequence: item.sequence,
        dueDate: item.dueDate,
        amountCents: item.amountCents,
        paidCents: item.paidCents,
        status: item.status,
      })),
      mode: request.mode,
      installmentCount: request.installmentCount,
    });
  }
  const raw = await invokeReceivableOperation<unknown>("quote-early-payoff", tenantSlug, {
    receivablePlanId: request.receivablePlanId,
    asOfDate: request.asOfDate,
    mode: request.mode,
    ...(request.mode === "LAST_N" ? { installmentCount: request.installmentCount } : {}),
  });
  return parseQuote(raw);
}

export interface OperationResult {
  operationNumber: string;
  [key: string]: unknown;
}

function demoResult(extra: Record<string, unknown>): OperationResult {
  return { operationNumber: "REC-DEMO", demo: true, ...extra };
}

export async function executeEarlyPayoff(
  tenantSlug: string,
  request: EarlyPayoffRequest & {
    idempotencyKey: string;
    settlementMode: "CHARGE" | "PAID_OFFLINE";
    paymentMethod?: string;
    expectedPayoffCents: bigint;
  },
): Promise<OperationResult> {
  if (env.useMocks) {
    await delay();
    return demoResult({ payoffAmountCents: request.expectedPayoffCents.toString() });
  }
  return invokeReceivableOperation<OperationResult>("execute-early-payoff", tenantSlug, {
    idempotencyKey: request.idempotencyKey,
    receivablePlanId: request.receivablePlanId,
    asOfDate: request.asOfDate,
    mode: request.mode,
    ...(request.mode === "LAST_N" ? { installmentCount: request.installmentCount } : {}),
    settlementMode: request.settlementMode,
    ...(request.settlementMode === "PAID_OFFLINE" ? { paymentMethod: request.paymentMethod } : {}),
    expectedPayoffCents: request.expectedPayoffCents.toString(),
  });
}

export async function createStandaloneCharge(
  tenantSlug: string,
  payload: Record<string, unknown>,
  idempotencyKey: string,
): Promise<OperationResult> {
  if (env.useMocks) {
    await delay();
    return demoResult({ amountCents: payload.amountCents });
  }
  return invokeReceivableOperation<OperationResult>("create-standalone-charge", tenantSlug, {
    idempotencyKey,
    ...payload,
  });
}

export async function renegotiateAgreement(
  tenantSlug: string,
  receivablePlanId: string,
  payload: Record<string, unknown>,
  idempotencyKey: string,
): Promise<OperationResult> {
  if (env.useMocks) {
    await delay();
    return demoResult({ principalCents: payload.principalCents });
  }
  return invokeReceivableOperation<OperationResult>("renegotiate-agreement", tenantSlug, {
    idempotencyKey,
    receivablePlanId,
    ...payload,
  });
}
