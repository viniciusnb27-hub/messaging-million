import { formatBRL } from "@yatta/domain";
import { env } from "./env";
import { supabase } from "./supabase";

/**
 * Comissões com o banco conectado (migration 202610200230_luto_comissao).
 *
 * A tela lê as views commission_entry_directory e commission_batch_directory
 * (security_invoker: o banco filtra pelo escopo de quem está logado — o
 * vendedor vê só as dele, o supervisor as da equipe, o financeiro todas) e
 * chama as funções do banco direto (supabase.rpc). Empresa e permissão são
 * conferidas dentro de cada função SECURITY DEFINER; não há Edge Function nem
 * bloco novo no supabase/config.toml.
 *
 * Os valores da regra (percentual, valor fixo, base, mensalidades, prazos)
 * ainda não foram respondidos pelo cliente: a tela só mostra e grava o que o
 * financeiro informar. Na demonstração (env.useMocks) nada aqui é chamado.
 */

export const COMMISSION_CONTEXT_RPC = "commission_context";
export const SAVE_COMMISSION_RULE_RPC = "command_save_commission_plan_rule";
export const RETIRE_COMMISSION_RULE_RPC = "command_retire_commission_plan_rule";
export const CREATE_COMMISSION_BATCH_RPC = "command_create_commission_batch";
export const APPROVE_COMMISSION_BATCH_RPC = "command_approve_commission_batch";
export const MARK_COMMISSION_BATCH_PAID_RPC = "command_mark_commission_batch_paid";
export const CANCEL_COMMISSION_BATCH_RPC = "command_cancel_commission_batch";
export const COMMISSION_REPORT_RPC = "commission_seller_report";
export const COMMISSION_ENTRIES_VIEW = "commission_entry_directory";
export const COMMISSION_BATCHES_VIEW = "commission_batch_directory";

export const MANAGE_COMMISSION_MESSAGE =
  "Só o financeiro ou o administrador pode fazer isso nas comissões.";

export type CommissionScope = "ALL" | "TEAM" | "OWN" | "NONE";
export type CommissionProductCode = "FUNERAL" | "TELEMEDICINE";
export type CommissionLineType = "PERCENTAGE" | "FIXED";
export type CommissionBase = "ADHESION" | "MONTHLY" | "BOTH";
export type Tone = "neutral" | "success" | "warning" | "danger" | "info";

export interface CommissionLine {
  type: CommissionLineType;
  basisPoints: number | null;
  fixedCents: number | null;
  base: CommissionBase;
  monthlyInstallmentsCount: number | null;
}

export interface CommissionRuleConfig {
  source: "COMMISSION_RULE" | "PLAN_RULES";
  ruleId: string | null;
  version: number | null;
  effectiveFrom: string | null;
  eligibilityDays: number;
  seller: CommissionLine;
  supervisor: CommissionLine | null;
  reversal: { onCancellationWithinDays: number | null; onDelinquencyWithinDays: number | null };
}

export interface CommissionProductRule {
  productCode: CommissionProductCode;
  configured: boolean;
  config: CommissionRuleConfig | null;
  missing: string[];
  legacyFirstPaymentRule: boolean;
}

export interface CommissionContext {
  organizationId: string;
  planTenant: boolean;
  scope: CommissionScope;
  canManage: boolean;
  currentSellerId: string | null;
  today: string;
  products: CommissionProductRule[];
}

export interface CommissionEntryRow {
  id: string;
  sellerId: string;
  sellerName: string;
  beneficiaryRole: "SELLER" | "SUPERVISOR";
  originSellerName: string | null;
  productCode: string;
  orderNumber: string;
  customerName: string;
  chargeKind: "ADHESION" | "MONTHLY" | null;
  installmentNumber: number | null;
  amountCents: bigint;
  status: string;
  eligibleAt: string | null;
  createdAt: string;
  isClawback: boolean;
  reversedAt: string | null;
  reason: string | null;
  batchNumber: string | null;
  batchStatus: string | null;
}

export interface CommissionBatchRow {
  id: string;
  number: string;
  status: string;
  periodStart: string;
  periodEnd: string;
  totalCents: bigint;
  entryCount: number;
  createdAt: string;
  approvedAt: string | null;
  paidAt: string | null;
  paymentReference: string | null;
  cancelReason: string | null;
}

export interface SellerReportRow {
  sellerId: string;
  sellerName: string;
  teamRole: string;
  entries: number;
  grossCents: bigint;
  clawbackCents: bigint;
  reversedCents: bigint;
  awaitingCents: bigint;
  eligibleCents: bigint;
  approvedCents: bigint;
  paidCents: bigint;
  netCents: bigint;
  supervisorNetCents: bigint;
}

export interface SellerReport {
  scope: CommissionScope;
  sellers: SellerReportRow[];
  totals: {
    entries: number;
    grossCents: bigint;
    clawbackCents: bigint;
    netCents: bigint;
    paidCents: bigint;
  };
}

export type SellerReportFilter = { batchId: string } | { periodStart: string; periodEnd: string };

// ---------------------------------------------------------------------------
// Conversões
// ---------------------------------------------------------------------------

function text(value: unknown): string {
  if (typeof value === "string") return value;
  if (typeof value === "number" || typeof value === "bigint") return String(value);
  return "";
}

function optionalText(value: unknown): string | null {
  const result = text(value);
  return result ? result : null;
}

function numberOrNull(value: unknown): number | null {
  if (value === null || value === undefined || value === "") return null;
  const parsed = Number(value);
  return Number.isFinite(parsed) ? parsed : null;
}

/** Centavos do banco (texto ou número) em bigint; inválido = 0. */
export function cents(value: unknown): bigint {
  const raw = text(value).trim();
  if (!/^-?\d+$/.test(raw)) return 0n;
  return BigInt(raw);
}

export function formatCents(value: bigint | number | string | null | undefined): string {
  if (value === null || value === undefined) return "—";
  return formatBRL(typeof value === "bigint" ? value : cents(value));
}

function record(value: unknown): Record<string, unknown> {
  return value && typeof value === "object" ? (value as Record<string, unknown>) : {};
}

function mapLine(value: unknown): CommissionLine | null {
  const data = record(value);
  const type = text(data.type);
  const base = text(data.base);
  if (
    (type !== "PERCENTAGE" && type !== "FIXED") ||
    !["ADHESION", "MONTHLY", "BOTH"].includes(base)
  ) {
    return null;
  }
  return {
    type,
    basisPoints: numberOrNull(data.basisPoints),
    fixedCents: numberOrNull(data.fixedCents),
    base: base as CommissionBase,
    monthlyInstallmentsCount: numberOrNull(data.monthlyInstallmentsCount),
  };
}

function mapConfig(value: unknown): CommissionRuleConfig | null {
  const data = record(value);
  const seller = mapLine(data.seller);
  if (!seller) return null;
  const reversal = record(data.reversal);
  return {
    source: text(data.source) === "COMMISSION_RULE" ? "COMMISSION_RULE" : "PLAN_RULES",
    ruleId: optionalText(data.ruleId),
    version: numberOrNull(data.version),
    effectiveFrom: optionalText(data.effectiveFrom),
    eligibilityDays: numberOrNull(data.eligibilityDays) ?? 0,
    seller,
    supervisor: mapLine(data.supervisor),
    reversal: {
      onCancellationWithinDays: numberOrNull(reversal.onCancellationWithinDays),
      onDelinquencyWithinDays: numberOrNull(reversal.onDelinquencyWithinDays),
    },
  };
}

function scopeValue(value: unknown): CommissionScope {
  const scope = text(value).toUpperCase();
  return scope === "ALL" || scope === "TEAM" || scope === "OWN" ? scope : "NONE";
}

export function mapCommissionContext(value: unknown): CommissionContext {
  const data = record(value);
  const products = Array.isArray(data.products) ? (data.products as unknown[]) : [];
  return {
    organizationId: text(data.organizationId),
    planTenant: data.planTenant === true,
    scope: scopeValue(data.scope),
    canManage: data.canManage === true,
    currentSellerId: optionalText(data.currentSellerId),
    today: text(data.today),
    products: products
      .map(record)
      .filter((item) => item.productCode === "FUNERAL" || item.productCode === "TELEMEDICINE")
      .map((item) => ({
        productCode: item.productCode as CommissionProductCode,
        configured: item.configured === true,
        config: mapConfig(item.config),
        missing: Array.isArray(item.missing)
          ? (item.missing as unknown[]).map(text).filter(Boolean)
          : [],
        legacyFirstPaymentRule: item.legacyFirstPaymentRule === true,
      })),
  };
}

export function mapCommissionEntryRow(row: Record<string, unknown>): CommissionEntryRow {
  const kind = text(row.charge_kind);
  return {
    id: text(row.id),
    sellerId: text(row.seller_id),
    sellerName: text(row.seller_name) || "Vendedor",
    beneficiaryRole: text(row.beneficiary_role) === "SUPERVISOR" ? "SUPERVISOR" : "SELLER",
    originSellerName: optionalText(row.origin_seller_name),
    productCode: text(row.product_code),
    orderNumber: text(row.order_number) || "—",
    customerName: text(row.customer_name) || "—",
    chargeKind: kind === "ADHESION" || kind === "MONTHLY" ? kind : null,
    installmentNumber: numberOrNull(row.installment_number),
    amountCents: cents(row.amount_cents),
    status: text(row.status) || "ESTIMATED",
    eligibleAt: optionalText(row.eligible_at),
    createdAt: text(row.created_at),
    isClawback: Boolean(optionalText(row.reversal_of_id)),
    reversedAt: optionalText(row.reversed_at),
    reason: optionalText(row.reason),
    batchNumber: optionalText(row.batch_number),
    batchStatus: optionalText(row.batch_status),
  };
}

export function mapCommissionBatchRow(row: Record<string, unknown>): CommissionBatchRow {
  return {
    id: text(row.id),
    number: text(row.number),
    status: text(row.status),
    periodStart: text(row.period_start),
    periodEnd: text(row.period_end),
    totalCents: cents(row.total_cents),
    entryCount: numberOrNull(row.entry_count) ?? 0,
    createdAt: text(row.created_at),
    approvedAt: optionalText(row.approved_at),
    paidAt: optionalText(row.paid_at),
    paymentReference: optionalText(row.payment_reference),
    cancelReason: optionalText(row.cancel_reason),
  };
}

export function mapSellerReport(value: unknown): SellerReport {
  const data = record(value);
  const sellers = Array.isArray(data.sellers) ? (data.sellers as unknown[]) : [];
  const totals = record(data.totals);
  return {
    scope: scopeValue(data.scope),
    sellers: sellers.map(record).map((item) => ({
      sellerId: text(item.sellerId),
      sellerName: text(item.sellerName) || "Vendedor",
      teamRole: text(item.teamRole) === "SUPERVISOR" ? "Supervisor" : "Vendedor",
      entries: numberOrNull(item.entries) ?? 0,
      grossCents: cents(item.grossCents),
      clawbackCents: cents(item.clawbackCents),
      reversedCents: cents(item.reversedCents),
      awaitingCents: cents(item.awaitingCents),
      eligibleCents: cents(item.eligibleCents),
      approvedCents: cents(item.approvedCents),
      paidCents: cents(item.paidCents),
      netCents: cents(item.netCents),
      supervisorNetCents: cents(item.supervisorNetCents),
    })),
    totals: {
      entries: numberOrNull(totals.entries) ?? 0,
      grossCents: cents(totals.grossCents),
      clawbackCents: cents(totals.clawbackCents),
      netCents: cents(totals.netCents),
      paidCents: cents(totals.paidCents),
    },
  };
}

// ---------------------------------------------------------------------------
// Textos da tela
// ---------------------------------------------------------------------------

const entryStatus: Record<string, { label: string; tone: Tone }> = {
  ESTIMATED: { label: "Prevista", tone: "neutral" },
  AWAITING_ELIGIBILITY: { label: "Aguardando prazo", tone: "warning" },
  ELIGIBLE: { label: "A pagar", tone: "info" },
  APPROVED: { label: "Aprovada", tone: "info" },
  PAID: { label: "Paga", tone: "success" },
  BLOCKED: { label: "Bloqueada", tone: "danger" },
  CANCELLED: { label: "Cancelada", tone: "neutral" },
  REVERSED: { label: "Estornada", tone: "danger" },
};

const batchStatus: Record<string, { label: string; tone: Tone }> = {
  DRAFT: { label: "Rascunho", tone: "warning" },
  APPROVED: { label: "Aprovado", tone: "info" },
  PROCESSING: { label: "Em pagamento", tone: "info" },
  PAID: { label: "Pago", tone: "success" },
  CANCELLED: { label: "Cancelado", tone: "neutral" },
};

export function commissionStatusLabel(code: string | null | undefined): {
  label: string;
  tone: Tone;
} {
  return entryStatus[text(code).toUpperCase()] ?? { label: text(code) || "—", tone: "neutral" };
}

export function batchStatusLabel(code: string | null | undefined): { label: string; tone: Tone } {
  return batchStatus[text(code).toUpperCase()] ?? { label: text(code) || "—", tone: "neutral" };
}

export function productLabel(code: string): string {
  if (code === "FUNERAL") return "Plano funerário";
  if (code === "TELEMEDICINE") return "Telemedicina";
  return code || "—";
}

export function scopeDescription(scope: CommissionScope): string {
  if (scope === "ALL") return "Você vê as comissões de todos os vendedores.";
  if (scope === "TEAM") return "Você vê as suas comissões e as dos vendedores da sua equipe.";
  if (scope === "OWN") return "Você vê só as suas comissões.";
  return "Seu acesso não mostra comissões. Fale com o financeiro.";
}

export function chargeLabel(
  entry: Pick<CommissionEntryRow, "chargeKind" | "installmentNumber">,
): string {
  if (entry.chargeKind === "ADHESION") return `Adesão · parcela ${entry.installmentNumber ?? "?"}`;
  if (entry.chargeKind === "MONTHLY") return `Mensalidade ${entry.installmentNumber ?? "?"}`;
  return "1º pagamento";
}

export function roleLabel(
  entry: Pick<CommissionEntryRow, "beneficiaryRole" | "originSellerName">,
): string {
  if (entry.beneficiaryRole === "SUPERVISOR") {
    return entry.originSellerName
      ? `Supervisor (venda de ${entry.originSellerName})`
      : "Supervisor";
  }
  return "Vendedor";
}

function percentText(basisPoints: number | null): string {
  if (basisPoints === null) return "?";
  return `${(basisPoints / 100).toLocaleString("pt-BR", { maximumFractionDigits: 2 })}%`;
}

/** "10% do valor de cada parcela da adesão e de cada uma das 3 primeiras mensalidades". */
export function lineSummary(line: CommissionLine): string {
  const count = line.monthlyInstallmentsCount ?? 0;
  const monthly =
    count === 1 ? "da 1ª mensalidade" : `de cada uma das ${count} primeiras mensalidades`;
  const target =
    line.base === "ADHESION"
      ? "de cada parcela da adesão"
      : line.base === "MONTHLY"
        ? monthly
        : `de cada parcela da adesão e ${monthly}`;
  if (line.type === "PERCENTAGE") return `${percentText(line.basisPoints)} do valor ${target}`;
  return `${formatCents(BigInt(line.fixedCents ?? 0))} por pagamento ${target}`;
}

export function eligibilityText(days: number): string {
  if (days <= 0) return "Fica a pagar no dia em que o cliente paga.";
  return `Fica a pagar ${days} ${days === 1 ? "dia" : "dias"} depois que o cliente paga.`;
}

export function reversalText(config: CommissionRuleConfig): string {
  const parts: string[] = [];
  const { onCancellationWithinDays: cancel, onDelinquencyWithinDays: late } = config.reversal;
  if (cancel !== null) parts.push(`cancelar em até ${cancel} dias`);
  if (late !== null) parts.push(`atrasar em até ${late} dias`);
  if (parts.length === 0) return "Sem estorno por cancelamento ou atraso.";
  return `Estorna se o cliente ${parts.join(" ou ")} depois da ativação.`;
}

const missingLabels: Record<string, string> = {
  type: "tipo (percentual ou valor fixo)",
  basisPoints: "percentual",
  fixedCents: "valor fixo",
  base: "base (adesão, mensalidade ou as duas)",
  monthlyInstallmentsCount: "quantas mensalidades pagam comissão",
};

/** Campo pendente do planRules em português. */
export function missingFieldLabel(path: string): string {
  if (path === "commission.effectiveFrom") return "a partir de quando a regra vale";
  if (path === "commission.payout.validationDays") return "quando a comissão fica a pagar";
  const last = path.split(".").pop() ?? path;
  return missingLabels[last] ?? path;
}

// ---------------------------------------------------------------------------
// Formulários
// ---------------------------------------------------------------------------

export interface CommissionLineForm {
  type: CommissionLineType;
  value: string;
  base: CommissionBase;
  monthlyCount: string;
}

export interface CommissionRuleForm {
  productCode: CommissionProductCode;
  seller: CommissionLineForm;
  supervisorEnabled: boolean;
  supervisor: CommissionLineForm;
  eligibilityDays: string;
  cancelDays: string;
  delinquencyDays: string;
  effectiveFrom: string;
  notes: string;
}

export type CommissionRuleErrors = Partial<
  Record<
    | "sellerValue"
    | "sellerMonthlyCount"
    | "supervisorValue"
    | "supervisorMonthlyCount"
    | "eligibilityDays"
    | "cancelDays"
    | "delinquencyDays"
    | "effectiveFrom"
    | "notes",
    string
  >
>;

export function emptyLineForm(): CommissionLineForm {
  return { type: "PERCENTAGE", value: "", base: "ADHESION", monthlyCount: "" };
}

export function emptyRuleForm(
  productCode: CommissionProductCode,
  today: string,
): CommissionRuleForm {
  return {
    productCode,
    seller: emptyLineForm(),
    supervisorEnabled: false,
    supervisor: emptyLineForm(),
    eligibilityDays: "0",
    cancelDays: "",
    delinquencyDays: "",
    effectiveFrom: today,
    notes: "",
  };
}

/** "10", "10,5" ou "10.5" → pontos-base (1000, 1050). */
export function parsePercentToBasisPoints(value: string): number | null {
  const normalized = value.trim().replace("%", "").replace(",", ".");
  if (!/^\d{1,3}(\.\d{1,2})?$/.test(normalized)) return null;
  const basisPoints = Math.round(Number(normalized) * 100);
  return basisPoints >= 0 && basisPoints <= 10000 ? basisPoints : null;
}

/** "20", "20,50" ou "R$ 1.234,56" → centavos. */
export function parseMoneyToCents(value: string): number | null {
  const normalized = value
    .trim()
    .replace(/^R\$\s*/i, "")
    .replace(/\./g, "")
    .replace(",", ".");
  if (!/^\d{1,7}(\.\d{1,2})?$/.test(normalized)) return null;
  return Math.round(Number(normalized) * 100);
}

function wholeNumber(value: string, min: number, max: number): number | null {
  const trimmed = value.trim();
  if (!/^\d+$/.test(trimmed)) return null;
  const parsed = Number(trimmed);
  return parsed >= min && parsed <= max ? parsed : null;
}

function isoDate(value: string): boolean {
  return /^\d{4}-\d{2}-\d{2}$/.test(value) && !Number.isNaN(Date.parse(`${value}T00:00:00Z`));
}

function lineErrors(
  line: CommissionLineForm,
  prefix: "seller" | "supervisor",
): CommissionRuleErrors {
  const errors: CommissionRuleErrors = {};
  const valueOk =
    line.type === "PERCENTAGE"
      ? parsePercentToBasisPoints(line.value) !== null
      : parseMoneyToCents(line.value) !== null;
  if (!valueOk) {
    errors[`${prefix}Value`] =
      line.type === "PERCENTAGE" ? "Informe o percentual (0 a 100)." : "Informe o valor em reais.";
  }
  if (line.base !== "ADHESION" && wholeNumber(line.monthlyCount, 1, 600) === null) {
    errors[`${prefix}MonthlyCount`] = "Informe quantas mensalidades pagam comissão (1 a 600).";
  }
  return errors;
}

export function validateRuleForm(form: CommissionRuleForm): CommissionRuleErrors {
  const errors: CommissionRuleErrors = { ...lineErrors(form.seller, "seller") };
  if (form.supervisorEnabled) Object.assign(errors, lineErrors(form.supervisor, "supervisor"));
  if (wholeNumber(form.eligibilityDays, 0, 365) === null) {
    errors.eligibilityDays = "Use de 0 a 365 dias (0 = no dia do pagamento).";
  }
  if (form.cancelDays.trim() && wholeNumber(form.cancelDays, 0, 3650) === null) {
    errors.cancelDays = "Use um número de dias ou deixe vazio para não estornar.";
  }
  if (form.delinquencyDays.trim() && wholeNumber(form.delinquencyDays, 0, 3650) === null) {
    errors.delinquencyDays = "Use um número de dias ou deixe vazio para não estornar.";
  }
  if (!isoDate(form.effectiveFrom)) errors.effectiveFrom = "Informe a data.";
  if (form.notes.length > 500) errors.notes = "Use até 500 caracteres.";
  return errors;
}

function lineInput(line: CommissionLineForm) {
  return {
    type: line.type,
    basisPoints: line.type === "PERCENTAGE" ? parsePercentToBasisPoints(line.value) : null,
    fixedCents: line.type === "FIXED" ? parseMoneyToCents(line.value) : null,
    base: line.base,
    monthlyInstallmentsCount:
      line.base === "ADHESION" ? null : wholeNumber(line.monthlyCount, 1, 600),
  };
}

/** Input de command_save_commission_plan_rule a partir do formulário válido. */
export function buildSaveRuleInput(tenantSlug: string, form: CommissionRuleForm) {
  const cancel = form.cancelDays.trim() ? wholeNumber(form.cancelDays, 0, 3650) : null;
  const late = form.delinquencyDays.trim() ? wholeNumber(form.delinquencyDays, 0, 3650) : null;
  return {
    tenantSlug,
    productCode: form.productCode,
    ...lineInput(form.seller),
    eligibilityDays: wholeNumber(form.eligibilityDays, 0, 365),
    supervisor: form.supervisorEnabled ? lineInput(form.supervisor) : null,
    reversal: { onCancellationWithinDays: cancel, onDelinquencyWithinDays: late },
    effectiveFrom: form.effectiveFrom,
    ...(form.notes.trim() ? { notes: form.notes.trim() } : {}),
  };
}

/** Do 1º dia do mês até hoje (datas AAAA-MM-DD). */
export function defaultPeriod(today: string): { periodStart: string; periodEnd: string } {
  const end = isoDate(today) ? today : new Date().toISOString().slice(0, 10);
  return { periodStart: `${end.slice(0, 8)}01`, periodEnd: end };
}

export function validatePeriod(
  periodStart: string,
  periodEnd: string,
  today?: string,
): string | null {
  if (!isoDate(periodStart) || !isoDate(periodEnd)) return "Informe o início e o fim do período.";
  if (periodEnd < periodStart) return "O fim do período é antes do início.";
  if (today && isoDate(today) && periodEnd > today)
    return "O fim do período não pode ser depois de hoje.";
  return null;
}

export function formatDate(value: string | null | undefined): string {
  if (!value) return "—";
  const day = value.slice(0, 10);
  if (!isoDate(day)) return value;
  const [year, month, date] = day.split("-");
  return `${date}/${month}/${year}`;
}

/**
 * Data do pagamento do lote para o banco: hoje (ou vazio) vai sem data e o
 * banco usa a hora atual; outro dia vai ao meio-dia de Brasília (o banco
 * recusa data no futuro).
 */
export function paidAtInput(paidAt: string, today: string): string | undefined {
  if (!isoDate(paidAt) || paidAt >= today) return undefined;
  return `${paidAt}T12:00:00-03:00`;
}

export function newBatchKey(): string {
  const random = globalThis.crypto?.randomUUID?.();
  return `commission-batch-${random ?? `${Date.now()}-${Math.random().toString(36).slice(2)}`}`;
}

// ---------------------------------------------------------------------------
// Banco
// ---------------------------------------------------------------------------

/** Erro do banco em texto para a tela. As mensagens de regra já vêm em português. */
export function toCommissionError(value: unknown, fallback: string): Error {
  const data = record(value);
  const code = text(data.code);
  const message = value instanceof Error ? value.message : text(data.message);
  if (code === "42501" && !message.trim()) return new Error(MANAGE_COMMISSION_MESSAGE);
  if (code === "PGRST202" || code === "42P01") {
    return new Error("O fechamento de comissões ainda não foi instalado neste banco.");
  }
  return new Error(message.trim() ? message : fallback);
}

async function callRpc<T>(
  name: string,
  input: Record<string, unknown>,
  fallback: string,
): Promise<T> {
  if (env.useMocks) throw new Error("Disponível só com o banco conectado.");
  const response = (await supabase.rpc(name, { input })) as { data: unknown; error: unknown };
  if (response.error) throw toCommissionError(response.error, fallback);
  return response.data as T;
}

async function readView(view: string, orderBy: string): Promise<Record<string, unknown>[]> {
  if (env.useMocks) throw new Error("Disponível só com o banco conectado.");
  const response = (await supabase.from(view).select("*").order(orderBy, { ascending: false })) as {
    data: unknown;
    error: unknown;
  };
  if (response.error)
    throw toCommissionError(response.error, "Não foi possível carregar as comissões.");
  return Array.isArray(response.data) ? (response.data as Record<string, unknown>[]) : [];
}

export const commissionQueryKeys = {
  context: (tenantSlug: string) => ["commission-context", tenantSlug] as const,
  entries: (tenantSlug: string) => ["commission-entries", tenantSlug] as const,
  batches: (tenantSlug: string) => ["commission-batches", tenantSlug] as const,
  report: (tenantSlug: string, filter: SellerReportFilter) =>
    ["commission-report", tenantSlug, JSON.stringify(filter)] as const,
};

export async function fetchCommissionContext(tenantSlug: string): Promise<CommissionContext> {
  const data = await callRpc<unknown>(
    COMMISSION_CONTEXT_RPC,
    { tenantSlug },
    "Não foi possível conferir o seu acesso às comissões.",
  );
  return mapCommissionContext(data);
}

export async function fetchCommissionEntries(): Promise<CommissionEntryRow[]> {
  const rows = await readView(COMMISSION_ENTRIES_VIEW, "created_at");
  return rows.map(mapCommissionEntryRow);
}

export async function fetchCommissionBatches(): Promise<CommissionBatchRow[]> {
  const rows = await readView(COMMISSION_BATCHES_VIEW, "created_at");
  return rows.map(mapCommissionBatchRow);
}

export async function fetchSellerReport(
  tenantSlug: string,
  filter: SellerReportFilter,
): Promise<SellerReport> {
  const data = await callRpc<unknown>(
    COMMISSION_REPORT_RPC,
    { tenantSlug, ...filter },
    "Não foi possível montar o relatório.",
  );
  return mapSellerReport(data);
}

export function saveCommissionRule(tenantSlug: string, form: CommissionRuleForm) {
  return callRpc<Record<string, unknown>>(
    SAVE_COMMISSION_RULE_RPC,
    buildSaveRuleInput(tenantSlug, form),
    "Não foi possível salvar a regra.",
  );
}

export function retireCommissionRule(
  tenantSlug: string,
  productCode: CommissionProductCode,
  reason?: string,
) {
  return callRpc<Record<string, unknown>>(
    RETIRE_COMMISSION_RULE_RPC,
    { tenantSlug, productCode, ...(reason?.trim() ? { reason: reason.trim() } : {}) },
    "Não foi possível encerrar a regra.",
  );
}

export function createCommissionBatch(
  tenantSlug: string,
  period: { periodStart: string; periodEnd: string },
  idempotencyKey: string,
) {
  return callRpc<Record<string, unknown>>(
    CREATE_COMMISSION_BATCH_RPC,
    { tenantSlug, ...period, idempotencyKey },
    "Não foi possível criar o lote.",
  );
}

export function approveCommissionBatch(batchId: string) {
  return callRpc<Record<string, unknown>>(
    APPROVE_COMMISSION_BATCH_RPC,
    { batchId },
    "Não foi possível aprovar o lote.",
  );
}

export function markCommissionBatchPaid(
  batchId: string,
  details: { paidAt?: string; paymentReference?: string; notes?: string },
) {
  const input: Record<string, unknown> = { batchId };
  if (details.paidAt) input.paidAt = details.paidAt;
  if (details.paymentReference?.trim()) input.paymentReference = details.paymentReference.trim();
  if (details.notes?.trim()) input.notes = details.notes.trim();
  return callRpc<Record<string, unknown>>(
    MARK_COMMISSION_BATCH_PAID_RPC,
    input,
    "Não foi possível marcar o lote como pago.",
  );
}

export function cancelCommissionBatch(batchId: string, reason: string) {
  return callRpc<Record<string, unknown>>(
    CANCEL_COMMISSION_BATCH_RPC,
    { batchId, reason: reason.trim() },
    "Não foi possível cancelar o lote.",
  );
}
