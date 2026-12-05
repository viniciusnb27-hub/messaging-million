import { gestorFunction } from "./edge-functions";
import { supabase } from "./supabase";
import type { EarlyPayoffMode, EarlyPayoffQuote, InstallmentStatus } from "./early-payoff";

/**
 * Cliente da Edge Function `receivable-operations` (cobrança avulsa,
 * quitação antecipada e renegociação). O modo mock (`env.useMocks`) fica em
 * `components/receivable-ops/service.ts`.
 */
export type ReceivableOperationAction =
  | "create-standalone-charge"
  | "quote-early-payoff"
  | "execute-early-payoff"
  | "cancel-early-payoff"
  | "renegotiate-agreement";

export type ChargeCategory =
  | "TRAFFIC_FINE"
  | "DAMAGE"
  | "TRANSFER_FEE"
  | "DOCUMENTATION"
  | "MAINTENANCE"
  | "DEPOSIT"
  | "OTHER";

export const chargeCategoryLabels: Record<ChargeCategory, string> = {
  TRAFFIC_FINE: "Multa de trânsito",
  DAMAGE: "Avaria",
  TRANSFER_FEE: "Taxa de transferência",
  DOCUMENTATION: "Documentação (IPVA, licenciamento)",
  MAINTENANCE: "Manutenção ou reparo",
  DEPOSIT: "Caução",
  OTHER: "Outra cobrança",
};

/** Tipos que só fazem sentido com veículos (venda ou locação). */
export const VEHICLE_CHARGE_CATEGORIES: ReadonlySet<ChargeCategory> = new Set<ChargeCategory>([
  "TRAFFIC_FINE",
  "TRANSFER_FEE",
]);

/** Nome do tipo de cobrança sem menção a veículos, para os demais tenants. */
const neutralChargeCategoryLabels: Partial<Record<ChargeCategory, string>> = {
  DOCUMENTATION: "Documentação",
};

export function chargeCategoryLabel(category: ChargeCategory, hasVehicles: boolean): string {
  return (!hasVehicles && neutralChargeCategoryLabels[category]) || chargeCategoryLabels[category];
}

/** Tipos oferecidos no cadastro da cobrança avulsa, conforme os módulos do tenant. */
export function chargeCategoryOptions(hasVehicles: boolean): ChargeCategory[] {
  return (Object.keys(chargeCategoryLabels) as ChargeCategory[]).filter(
    (category) => hasVehicles || !VEHICLE_CHARGE_CATEGORIES.has(category),
  );
}

export type ScheduleType = "VEHICLE_SALE" | "VEHICLE_RENT" | "PROPERTY_RENT" | "STANDALONE_CHARGE";

export interface ReceivablePlanSummary {
  id: string;
  scheduleType: ScheduleType;
  status: string;
  agreementId: string | null;
  agreementNumber: string | null;
  agreementType: string | null;
  counterpartyId: string;
  customer: string;
  assetId: string | null;
  assetName: string | null;
  chargeCategory: ChargeCategory | null;
  description: string | null;
  principalCents: bigint;
  installmentCount: number | null;
  financingMonthlyRateBasisPoints: number;
  lateFeeBasisPoints: number;
  lateInterestMonthlyBasisPoints: number;
  graceDays: number;
  earlyPaymentDiscountBasisPoints: number;
  openInstallments: number;
  overdueInstallments: number;
  openBalanceCents: bigint;
  updatedBalanceCents: bigint;
  nextDueDate: string | null;
}

export interface ReceivableInstallmentRow {
  id: string;
  planId: string;
  sequence: number;
  dueDate: string;
  amountCents: bigint;
  paidCents: bigint;
  status: InstallmentStatus;
  kind: "REGULAR" | "EARLY_PAYOFF";
}

type Row = Record<string, unknown>;

function str(value: unknown): string {
  return typeof value === "string" ? value : typeof value === "number" ? String(value) : "";
}

function nullableStr(value: unknown): string | null {
  const result = str(value);
  return result ? result : null;
}

function cents(value: unknown): bigint {
  const raw = str(value);
  return /^-?\d+$/.test(raw) ? BigInt(raw) : 0n;
}

function int(value: unknown): number {
  const parsed = Number(str(value) || "0");
  return Number.isSafeInteger(parsed) ? parsed : 0;
}

export function mapPlanRow(row: Row): ReceivablePlanSummary {
  return {
    id: str(row.id),
    scheduleType: str(row.schedule_type) as ScheduleType,
    status: str(row.status),
    agreementId: nullableStr(row.agreement_id),
    agreementNumber: nullableStr(row.agreement_number),
    agreementType: nullableStr(row.agreement_type),
    counterpartyId: str(row.counterparty_id),
    customer: str(row.customer) || "—",
    assetId: nullableStr(row.asset_id),
    assetName: nullableStr(row.asset_name),
    chargeCategory: nullableStr(row.charge_category) as ChargeCategory | null,
    description: nullableStr(row.description),
    principalCents: cents(row.principal_cents),
    installmentCount: row.installment_count == null ? null : int(row.installment_count),
    financingMonthlyRateBasisPoints: int(row.financing_monthly_rate_basis_points),
    lateFeeBasisPoints: int(row.late_fee_basis_points),
    lateInterestMonthlyBasisPoints: int(row.late_interest_monthly_basis_points),
    graceDays: int(row.grace_days),
    earlyPaymentDiscountBasisPoints: int(row.early_payment_discount_basis_points),
    openInstallments: int(row.open_installments),
    overdueInstallments: int(row.overdue_installments),
    openBalanceCents: cents(row.open_balance_cents),
    updatedBalanceCents: cents(row.updated_balance_cents),
    nextDueDate: nullableStr(row.next_due_date),
  };
}

export function mapInstallmentRow(row: Row): ReceivableInstallmentRow {
  return {
    id: str(row.id),
    planId: str(row.receivable_plan_id),
    sequence: int(row.sequence),
    dueDate: str(row.due_date),
    amountCents: cents(row.original_amount_cents),
    paidCents: cents(row.paid_amount_cents),
    status: str(row.status) as InstallmentStatus,
    kind: str(row.installment_kind) === "EARLY_PAYOFF" ? "EARLY_PAYOFF" : "REGULAR",
  };
}

function lines(value: unknown): Row[] {
  return Array.isArray(value) ? (value as Row[]) : [];
}

/** Converte a cotação devolvida por `command_quote_early_payoff`. */
export function parseQuote(raw: unknown): EarlyPayoffQuote {
  const quote = (raw ?? {}) as Row;
  return {
    asOfDate: str(quote.asOfDate),
    mode: str(quote.mode) as EarlyPayoffMode,
    monthlyRateBasisPoints: int(quote.monthlyRateBasisPoints),
    lines: lines(quote.lines).map((line) => ({
      installmentId: str(line.installmentId),
      sequence: int(line.sequence),
      dueDate: str(line.dueDate),
      daysAhead: int(line.daysAhead),
      balanceCents: cents(line.balanceCents),
      presentValueCents: cents(line.presentValueCents),
      discountCents: cents(line.discountCents),
    })),
    nominalCents: cents(quote.nominalCents),
    presentValueCents: cents(quote.presentValueCents),
    discountCents: cents(quote.discountCents),
    remainingFutureInstallments: int(quote.remainingFutureInstallments),
    overdue: lines(quote.overdue).map((line) => ({
      installmentId: str(line.installmentId),
      sequence: int(line.sequence),
      dueDate: str(line.dueDate),
      balanceCents: cents(line.balanceCents),
    })),
    overdueBalanceCents: cents(quote.overdueBalanceCents),
  };
}

function asError(value: unknown): Error {
  if (value instanceof Error) return value;
  return new Error(typeof value === "string" ? value : "Operação não disponível.");
}

/** Lê a mensagem em português que a Edge Function devolve em `error.message`. */
async function functionErrorMessage(error: unknown): Promise<Error> {
  const context = (error as { context?: unknown } | null)?.context;
  if (context instanceof Response) {
    try {
      const body = (await context.clone().json()) as { error?: { message?: unknown } };
      const message = body.error?.message;
      if (typeof message === "string" && message) return new Error(message);
    } catch {
      // Resposta sem JSON: cai para a mensagem padrão do cliente.
    }
  }
  return asError(error);
}

export interface ReceivableOperationResponse<T> {
  ok: boolean;
  result: T;
  requestId?: string;
}

export async function invokeReceivableOperation<T>(
  action: ReceivableOperationAction,
  tenantSlug: string,
  payload: Record<string, unknown>,
): Promise<T> {
  const response = await supabase.functions.invoke(gestorFunction("receivable-operations"), {
    body: { action, tenantSlug, ...payload },
  });
  const error: unknown = response.error;
  if (error) throw await functionErrorMessage(error);
  const data = response.data as ReceivableOperationResponse<T>;
  return data.result;
}

export async function loadReceivablePlans(): Promise<ReceivablePlanSummary[]> {
  const { data, error } = await supabase
    .from("app_receivable_operation_plans")
    .select("*")
    .in("status", ["ACTIVE", "SUSPENDED"])
    .order("created_at", { ascending: false });
  if (error) throw error;
  return ((data ?? []) as Row[]).map(mapPlanRow);
}

export async function loadReceivableInstallments(
  planId: string,
): Promise<ReceivableInstallmentRow[]> {
  const { data, error } = await supabase
    .from("app_receivable_operation_installments")
    .select("*")
    .eq("receivable_plan_id", planId)
    .order("sequence", { ascending: true });
  if (error) throw error;
  return ((data ?? []) as Row[]).map(mapInstallmentRow);
}

export function newIdempotencyKey(prefix: string): string {
  return `${prefix}-${crypto.randomUUID()}`;
}
