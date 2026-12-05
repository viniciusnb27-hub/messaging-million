import { parseMoneyCents } from "../components/imports/celomar/parsers";
import { supabase } from "./supabase";

/**
 * Mensalidades do plano da família e baixa manual no balcão (frente J3).
 *
 * As mensalidades são as receivable_obligations dos acordos SUBSCRIPTION da
 * família (billing_agreements.household_id). A baixa chama
 * gestor.command_record_plan_offline_payment (migration
 * 202610200020_luto_pagamento_ativa, frente G15), que confere empresa de
 * planos, finance.write, idempotência, valor, data e status, calcula multa e
 * juros e cancela as cobranças abertas da fatura no Asaas.
 *
 * Comprovante: só o número do recibo. Enviar arquivo para uploaded_files
 * pede documents.manage ou admin.full e não há padrão de envio na web; fica
 * para depois.
 */

export type InstallmentStatus =
  | "PLANNED"
  | "OPEN"
  | "PARTIALLY_PAID"
  | "PAID"
  | "OVERDUE"
  | "CANCELLED"
  | "RENEGOTIATED"
  | "WRITTEN_OFF";

export type OfflinePaymentMethod = "CASH" | "PIX" | "TRANSFER" | "CARD" | "OTHER";
export type OfflinePaymentChannel = "COUNTER" | "COLLECTOR" | "OTHER";

export interface PlanInstallment {
  id: string;
  agreementNumber: string;
  sequence: number;
  description: string;
  dueDate: string;
  status: InstallmentStatus;
  /** Saldo da mensalidade (sem multa e juros, que o banco calcula na baixa). */
  openCents: number;
}

export interface FamilyInstallments {
  organizationId: string;
  householdId: string | null;
  installments: PlanInstallment[];
}

export const installmentStatusText: Record<
  InstallmentStatus,
  { label: string; tone: "neutral" | "success" | "warning" | "danger" | "info" }
> = {
  PLANNED: { label: "Prevista", tone: "neutral" },
  OPEN: { label: "Em aberto", tone: "info" },
  PARTIALLY_PAID: { label: "Paga em parte", tone: "warning" },
  PAID: { label: "Paga", tone: "success" },
  OVERDUE: { label: "Vencida", tone: "danger" },
  CANCELLED: { label: "Cancelada", tone: "neutral" },
  RENEGOTIATED: { label: "Renegociada", tone: "neutral" },
  WRITTEN_OFF: { label: "Baixada como perda", tone: "neutral" },
};

export const paymentMethodOptions: Array<{ value: OfflinePaymentMethod; label: string }> = [
  { value: "CASH", label: "Dinheiro" },
  { value: "PIX", label: "Pix" },
  { value: "TRANSFER", label: "Transferência" },
  { value: "CARD", label: "Cartão" },
  { value: "OTHER", label: "Outra" },
];

export const paymentChannelOptions: Array<{ value: OfflinePaymentChannel; label: string }> = [
  { value: "COUNTER", label: "Balcão" },
  { value: "COLLECTOR", label: "Cobrador" },
  { value: "OTHER", label: "Outro" },
];

const OPEN_STATUSES: readonly InstallmentStatus[] = [
  "PLANNED",
  "OPEN",
  "OVERDUE",
  "PARTIALLY_PAID",
];

/** A baixa manual só vale para mensalidade ainda não paga. */
export function canRecordOffline(status: InstallmentStatus): boolean {
  return OPEN_STATUSES.includes(status);
}

type Row = Record<string, unknown>;

function list(value: unknown): Row[] {
  return Array.isArray(value)
    ? value.filter((item): item is Row => item !== null && typeof item === "object")
    : [];
}

function text(value: unknown): string {
  return typeof value === "string" ? value : typeof value === "number" ? String(value) : "";
}

function cents(value: unknown): number {
  const parsed = Number(value ?? 0);
  return Number.isFinite(parsed) ? Math.round(parsed) : 0;
}

const statusCodes = Object.keys(installmentStatusText) as InstallmentStatus[];

export function mapInstallments(
  value: unknown,
  agreements: Map<string, string>,
): PlanInstallment[] {
  return list(value).map((row) => {
    const status = statusCodes.find((code) => code === row.status) ?? "OPEN";
    const open =
      cents(row.original_amount_cents) +
      cents(row.correction_cents) -
      cents(row.paid_amount_cents) -
      cents(row.waived_amount_cents);
    return {
      id: text(row.id),
      agreementNumber: agreements.get(text(row.billing_agreement_id)) ?? "",
      sequence: cents(row.sequence),
      description: text(row.description) || "Mensalidade",
      dueDate: text(row.due_date),
      status,
      openCents: Math.max(0, open),
    };
  });
}

function readError(error: unknown, fallback: string): Error {
  return error instanceof Error ? error : new Error(fallback);
}

/** Mensalidades do plano da família da conta (visão 360). */
export async function loadFamilyInstallments(
  customerAccountId: string,
): Promise<FamilyInstallments> {
  const account = (await supabase
    .from("customer_accounts")
    .select("organization_id, household_id")
    .eq("id", customerAccountId)
    .maybeSingle()) as { data: Row | null; error: unknown };
  if (account.error) throw readError(account.error, "Não foi possível abrir a família.");
  const organizationId = text(account.data?.organization_id);
  const householdId = text(account.data?.household_id) || null;
  if (!householdId) return { organizationId, householdId: null, installments: [] };

  const agreementsResponse = (await supabase
    .from("billing_agreements")
    .select("id, number")
    .eq("household_id", householdId)
    .eq("source_kind", "SUBSCRIPTION")) as { data: unknown; error: unknown };
  if (agreementsResponse.error) {
    throw readError(agreementsResponse.error, "Não foi possível carregar as mensalidades.");
  }
  const agreements = new Map(
    list(agreementsResponse.data).map((row) => [text(row.id), text(row.number)]),
  );
  if (agreements.size === 0) return { organizationId, householdId, installments: [] };

  const obligations = (await supabase
    .from("receivable_obligations")
    .select(
      "id, billing_agreement_id, sequence, description, due_date, original_amount_cents, paid_amount_cents, waived_amount_cents, correction_cents, status",
    )
    .in("billing_agreement_id", [...agreements.keys()])
    .in("status", [...OPEN_STATUSES, "PAID"])
    .order("due_date", { ascending: true })
    .limit(60)) as { data: unknown; error: unknown };
  if (obligations.error) {
    throw readError(obligations.error, "Não foi possível carregar as mensalidades.");
  }
  return {
    organizationId,
    householdId,
    installments: mapInstallments(obligations.data, agreements),
  };
}

// ---------------------------------------------------------------------------
// Formulário da baixa
// ---------------------------------------------------------------------------

export interface OfflinePaymentForm {
  amount: string;
  paidDate: string;
  paymentMethod: OfflinePaymentMethod | "";
  channel: OfflinePaymentChannel;
  collectedBy: string;
  receiptNumber: string;
  notes: string;
}

export type OfflinePaymentErrors = Partial<Record<keyof OfflinePaymentForm, string>>;

/** Data de hoje em São Paulo (aaaa-mm-dd). */
export function todaySaoPaulo(now = new Date()): string {
  return new Intl.DateTimeFormat("en-CA", {
    timeZone: "America/Sao_Paulo",
    year: "numeric",
    month: "2-digit",
    day: "2-digit",
  }).format(now);
}

function centsToInput(value: number): string {
  return `${Math.floor(value / 100)},${String(value % 100).padStart(2, "0")}`;
}

export function emptyOfflinePaymentForm(installment: PlanInstallment, today: string) {
  return {
    amount: centsToInput(installment.openCents),
    paidDate: today,
    paymentMethod: "",
    channel: "COUNTER",
    collectedBy: "",
    receiptNumber: "",
    notes: "",
  } satisfies OfflinePaymentForm;
}

function addDays(iso: string, days: number): string {
  const date = new Date(`${iso}T12:00:00Z`);
  date.setUTCDate(date.getUTCDate() + days);
  return date.toISOString().slice(0, 10);
}

export function validateOfflinePayment(
  form: OfflinePaymentForm,
  today: string,
): { errors: OfflinePaymentErrors; amountCents: number } {
  const errors: OfflinePaymentErrors = {};
  const amount = parseMoneyCents(form.amount);
  let amountCents = 0;
  if (!amount.ok || amount.value <= 0)
    errors.amount = "Informe o valor recebido, por exemplo 89,90.";
  else amountCents = amount.value;
  if (!/^\d{4}-\d{2}-\d{2}$/.test(form.paidDate)) errors.paidDate = "Informe a data do pagamento.";
  else if (form.paidDate > today) errors.paidDate = "A data do pagamento não pode ser no futuro.";
  else if (form.paidDate < addDays(today, -31)) {
    errors.paidDate = "Pagamento com mais de 31 dias: registre com o financeiro.";
  }
  if (!form.paymentMethod) errors.paymentMethod = "Escolha a forma de pagamento.";
  if (form.channel === "COLLECTOR" && !form.collectedBy.trim()) {
    errors.collectedBy = "Informe o nome do cobrador.";
  }
  if (form.collectedBy.trim().length > 120) errors.collectedBy = "Use até 120 letras.";
  if (form.receiptNumber.trim().length > 60) errors.receiptNumber = "Use até 60 caracteres.";
  if (form.notes.trim().length > 500) errors.notes = "Use até 500 letras.";
  return { errors, amountCents };
}

/**
 * Hora do pagamento: hoje vale o momento atual; dia anterior vale meio-dia de
 * São Paulo (o banco recusa data no futuro e conta o dia no fuso da empresa).
 */
export function paidAtFor(paidDate: string, today: string, now = new Date()): string {
  return paidDate === today ? now.toISOString() : `${paidDate}T12:00:00-03:00`;
}

export function newOfflinePaymentKey(): string {
  const random =
    typeof crypto !== "undefined" && "randomUUID" in crypto
      ? crypto.randomUUID()
      : `${Date.now()}-${Math.random().toString(36).slice(2)}`;
  return `balcao-${random}`;
}

export const OFFLINE_PAYMENT_PERMISSION_MESSAGE =
  "Você não tem permissão para registrar pagamento no balcão.";

function formatReais(value: number): string {
  return `R$ ${Math.floor(value / 100)
    .toString()
    .replace(/\B(?=(\d{3})+(?!\d))/g, ".")},${String(value % 100).padStart(2, "0")}`;
}

/** Erro do banco em texto simples para a tela. */
export function offlinePaymentError(error: unknown): Error {
  const data = (error ?? {}) as { code?: unknown; message?: unknown };
  const code = typeof data.code === "string" ? data.code : "";
  const message =
    error instanceof Error ? error.message : typeof data.message === "string" ? data.message : "";
  if (code === "PGRST202") {
    return new Error("A baixa manual ainda não foi instalada neste banco.");
  }
  const over = /valor maior que o devido \(R\$ (\d+) em centavos\)/i.exec(message);
  if (over) {
    return new Error(
      `O valor passa do que é devido hoje (${formatReais(Number(over[1]))}, com multa e juros).`,
    );
  }
  if (code === "42501") return new Error(OFFLINE_PAYMENT_PERMISSION_MESSAGE);
  // As mensagens do comando já vêm em português.
  if (/[À-ÿ]/.test(message)) {
    const trimmed = message.trim();
    return new Error(trimmed.charAt(0).toUpperCase() + trimmed.slice(1));
  }
  return new Error("Não foi possível registrar o pagamento. Tente de novo.");
}

export interface RecordOfflinePaymentInput {
  organizationId: string;
  installmentId: string;
  amountCents: number;
  paidAt: string;
  paymentMethod: OfflinePaymentMethod;
  channel: OfflinePaymentChannel;
  collectedBy: string;
  receiptNumber: string;
  notes: string;
  idempotencyKey: string;
}

export async function recordOfflinePayment(
  input: RecordOfflinePaymentInput,
): Promise<Record<string, unknown>> {
  const response = (await supabase.rpc("command_record_plan_offline_payment", {
    input: {
      organizationId: input.organizationId,
      receivableObligationId: input.installmentId,
      amountCents: input.amountCents,
      paidAt: input.paidAt,
      paymentMethod: input.paymentMethod,
      channel: input.channel,
      collectedBy: input.collectedBy.trim(),
      receiptNumber: input.receiptNumber.trim(),
      notes: input.notes.trim(),
      idempotencyKey: input.idempotencyKey,
    },
  })) as { data: unknown; error: unknown };
  if (response.error) throw offlinePaymentError(response.error);
  return response.data !== null && typeof response.data === "object"
    ? (response.data as Record<string, unknown>)
    : {};
}
