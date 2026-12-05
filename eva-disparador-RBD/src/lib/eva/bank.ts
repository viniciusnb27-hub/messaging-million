import { createRpcCaller } from "@/lib/eva/rpc";
import { num, rec, str } from "@/lib/eva/json-parse";

// Pagamento de comissão pela conta bancária (flag eva.bank_payouts, desligada por padrão).
// As RPCs são de outra frente e não estão nos tipos gerados: o chamador único fica em rpc.ts.
export const FLAG_BANK_PAYOUTS = "eva.bank_payouts";

// Estas RPCs ainda não estão em produção, então não entram no catálogo gerado (rpc-types.ts).
// Quando entrarem, tirar este cast.
const rpc = createRpcCaller("eva_bank_rpc_failed") as unknown as (
  name: string,
  args?: Record<string, unknown>,
) => Promise<unknown>;

export type PixKeyType = "cpf" | "cnpj" | "email" | "phone" | "random";

export const PIX_KEY_TYPE_LABELS: Record<PixKeyType, string> = {
  cpf: "CPF",
  cnpj: "CNPJ",
  email: "E-mail",
  phone: "Celular",
  random: "Chave aleatória",
};

export type BankAccountStatus = "none" | "pending" | "active" | "blocked" | "unknown";

export type BankAccount = {
  status: BankAccountStatus;
  pixKeyMasked: string | null;
  provider: string | null;
  /** Saldo devedor do vendedor, em centavos: será descontado das próximas comissões. */
  debtCents: number;
  /** Saldo do vendedor com as comissões canceladas, em centavos: zero ou negativo, entra na hora. */
  negativeBalanceCents: number;
  cancellations: BankCancellation[];
};

export type BankCancellation = {
  id: string;
  saleLabel: string;
  amountCents: number;
  reason: string | null;
  awaitingPayout: boolean;
  createdAt: string | null;
};

/** Caixinhas do vendedor: a liberar por mês e o que a EVA já transferiu para a conta dele. */
export type SellerBalance = {
  enabled: boolean;
  franchiseSeller: boolean;
  currentMonthCents: number;
  nextMonthCents: number;
  thirdMonthCents: number;
  releasedCents: number;
  debtCents: number;
};

/** Divisão do recebido no mês. A franquia é líquida da comissão e pode ficar negativa. */
export type SaleSplitMonth = {
  enabled: boolean;
  grossCents: number;
  taxCents: number;
  lsxCents: number;
  sellerCents: number;
  franchiseNetCents: number;
  yattaCents: number;
  count: number;
};

export type FranchiseEntry = {
  id: string;
  kind: string;
  amountCents: number;
  createdAt: string | null;
  description: string | null;
  saleLabel: string | null;
};

export type FranchiseBalance = { balanceCents: number; entries: FranchiseEntry[] };

export type PendingPayout = {
  id: string;
  beneficiaryName: string;
  amountCents: number;
  kind: string;
  createdAt: string | null;
};

type PayoutSummary = PendingPayout;

/** Ordem travada: o banco não deu resposta segura e só uma pessoa decide. */
export type StuckPayout = PayoutSummary & {
  failureReason: string;
  providerPayoutId: string | null;
  providerStatus: string | null;
  /** O banco ainda pode concluir: fechar como não pago pede confirmação explícita. */
  failedNeedsConfirmation: boolean;
  idempotencyKey: string | null;
  /** Ninguém resolve a própria ordem: a tela esconde a ação. */
  ownPayout: boolean;
};

/** Ordem aprovada que não sai: a conta do vendedor não está pronta ou a comissão está em conferência. */
export type ParkedPayout = PayoutSummary & {
  parkedReason: string;
  beneficiaryUserId: string;
  ownPayout: boolean;
};

/** Ordem que falhou de comissão ainda devida: a Diretoria abre outra ordem. */
export type FailedPayout = PayoutSummary & {
  failureReason: string;
  providerPayoutId: string | null;
  providerStatus: string | null;
  /** Até esta data o banco ainda pode concluir a ordem antiga. */
  keyOpenUntil: string | null;
  ownPayout: boolean;
};

/** Conta ativa da empresa: define em que banco e ambiente a carteira da pessoa é registrada. */
export type SourceAccount = { provider: string; environment: string };

export type PayoutAttention = {
  stuck: StuckPayout[];
  parked: ParkedPayout[];
  failed: FailedPayout[];
  sourceAccounts: SourceAccount[];
};

export type PayoutResolution = "paid" | "failed";

export type ChargeReview = {
  id: string;
  amountCents: number;
  dueDate: string | null;
  method: string;
  reviewReason: string;
  externalReference: string;
  externalChargeId: string | null;
};

export type ChargeResolution = "OPEN" | "FAILED";

const STATUS_LABELS: Record<BankAccountStatus, string> = {
  none: "Sem conta cadastrada",
  pending: "Em análise",
  active: "Conta ativa",
  blocked: "Conta bloqueada",
  unknown: "Situação indisponível",
};

export function bankStatusLabel(status: BankAccountStatus) {
  return STATUS_LABELS[status];
}

export function bankStatusTone(status: BankAccountStatus) {
  if (status === "active") return "success" as const;
  if (status === "blocked") return "danger" as const;
  if (status === "pending") return "warning" as const;
  return "neutral" as const;
}

const KIND_LABELS: Record<string, string> = {
  commission: "Comissão",
  franchise_share: "Participação da franquia",
  payout: "Repasse",
  refund: "Estorno",
  adjustment: "Ajuste",
  fee: "Taxa",
};

export function bankKindLabel(kind: string) {
  return KIND_LABELS[kind] ?? "Lançamento";
}

const PARKED_REASON_LABELS: Record<string, string> = {
  account_missing: "A ordem ficou sem conta do vendedor.",
  account_pending: "A conta do vendedor ainda está em análise.",
  account_blocked: "A conta do vendedor está bloqueada.",
  account_replaced: "O vendedor trocou a chave Pix depois da aprovação.",
  account_closed: "A conta do vendedor foi encerrada.",
  account_without_wallet: "A conta do vendedor ainda não tem carteira no banco.",
  account_environment_mismatch: "A empresa não tem conta ativa no banco da conta do vendedor.",
  commission_on_hold: "A comissão desta ordem está em conferência.",
};

export function parkedReasonLabel(reason: string) {
  return PARKED_REASON_LABELS[reason] ?? "A conta do vendedor não está pronta para receber.";
}

const BANK_RESPONSE_LABELS: Record<string, string> = {
  PROCESSING: "O banco aceitou e ainda está processando.",
  REJECTED: "O banco recusou.",
  NOT_SENT: "A transferência não chegou a ser enviada.",
  REVERSED: "O banco informou estorno.",
  SEND_INTERRUPTED: "O envio parou no meio.",
  STALE_PROCESSING: "O envio parou sem resultado gravado.",
  IDEMPOTENCY_CONFLICT: "A referência já foi usada em outro pedido.",
  LOOKUP_NOT_FOUND: "O extrato ainda não mostra esta transferência.",
  LOOKUP_UNAVAILABLE: "O extrato não pôde ser consultado.",
  LOOKUP_AMBIGUOUS: "O extrato mostra mais de um lançamento.",
};

/** Última resposta do banco, para quem decide. Status novo cai no texto que não afirma nada. */
export function bankResponseLabel(status: string | null) {
  return (status && BANK_RESPONSE_LABELS[status]) ?? "O banco não deu uma resposta firme.";
}

export function environmentLabel(environment: string) {
  return environment === "production" ? "produção" : "teste";
}

const CHARGE_REVIEW_LABELS: Record<string, string> = {
  gateway_charge_outcome_unknown: "O envio não teve resposta: a cobrança pode existir no provedor.",
  gateway_charge_dispatch_lost: "O envio parou no meio: a cobrança pode existir no provedor.",
  gateway_charge_id_conflict: "O provedor devolveu um número que já está em outra cobrança.",
  gateway_charge_amount_mismatch: "O valor no provedor é diferente do valor cobrado.",
};

export function chargeReviewLabel(reason: string) {
  return CHARGE_REVIEW_LABELS[reason] ?? "A cobrança precisa de conferência no provedor.";
}

const RESOLVE_ERROR_LABELS: Record<string, string> = {
  payout_provider_id_in_use: "Este número do banco já está em outra ordem.",
  payout_provider_id_mismatch: "O número é diferente do que já está gravado nesta ordem.",
  payout_provider_id_required: "Informe o número do lançamento no banco.",
  payout_not_stuck: "Esta ordem já foi resolvida.",
  payout_bank_confirmation_required: "Confirme que o banco não vai concluir esta transferência.",
  payout_not_reopenable: "Esta ordem não pode mais ser reaberta.",
  payout_not_parked: "Esta ordem não está parada: ela sai sozinha.",
  payout_already_reopened: "Já existe outra ordem para esta comissão.",
  payout_commission_not_payable: "A comissão desta ordem não está disponível para pagamento.",
  payout_old_key_open: "O banco ainda pode concluir a ordem antiga. Espere o prazo.",
  payout_old_key_confirmation_required: "Confirme que a ordem antiga não foi concluída no banco.",
  bank_wallet_in_use: "Esta carteira já está em outra conta.",
  bank_wallet_invalid: "Informe o número da carteira, sem espaços.",
  bank_wallet_has_open_orders:
    "Esta pessoa tem ordem em andamento. Resolva a ordem antes de trocar a carteira.",
  bank_wallet_other_empresa_open_orders:
    "Esta pessoa tem ordem em andamento em outra empresa. Espere a ordem terminar antes de trocar a carteira.",
  bank_wallet_self_forbidden: "Outra pessoa da Diretoria precisa registrar a sua carteira.",
  bank_account_required: "Esta pessoa ainda não cadastrou a chave Pix.",
  bank_account_blocked: "A conta desta pessoa está bloqueada.",
  gateway_charge_external_id_in_use: "Este número já está em outra cobrança.",
  gateway_charge_external_id_mismatch:
    "O número é diferente do que já está gravado nesta cobrança.",
  gateway_charge_external_id_required: "Informe o número da cobrança no provedor.",
  gateway_charge_not_in_review: "Esta cobrança já foi resolvida.",
};

export function resolveErrorLabel(error: unknown) {
  const code = error instanceof Error ? error.message : "";
  return RESOLVE_ERROR_LABELS[code] ?? "Não foi possível registrar agora. Tente de novo.";
}

/** Status devolvido por eva_bank_my_account para o status da tela. */
const BANK_STATUS_FROM_API: Record<string, BankAccountStatus> = {
  disabled: "none",
  missing: "none",
  none: "none",
  pending_validation: "pending",
  pending: "pending",
  active: "active",
  blocked: "blocked",
};

/** Tipo aceito por eva_bank_my_pix_key_set. */
const PIX_KEY_TYPE_TO_API: Record<PixKeyType, string> = {
  cpf: "CPF",
  cnpj: "CNPJ",
  email: "EMAIL",
  phone: "PHONE",
  random: "EVP",
};

export function readBankAccount(raw: unknown): BankAccount {
  const r = rec(raw);
  const status = str(r.status);
  return {
    status: status ? (BANK_STATUS_FROM_API[status] ?? "unknown") : "none",
    pixKeyMasked: str(r.pixKeyMasked) || null,
    provider: str(r.provider) || null,
    debtCents: Math.max(0, num(r.debtCents)),
    negativeBalanceCents: Math.min(0, num(r.negativeBalanceCents)),
    cancellations: (Array.isArray(r.cancellations) ? r.cancellations : [])
      .map((item) => {
        const c = rec(item);
        return {
          id: str(c.id) ?? "",
          saleLabel: str(c.saleLabel) ?? "Venda não identificada",
          amountCents: num(c.amountCents),
          reason: str(c.reason),
          awaitingPayout: str(c.status) === "awaiting_payout_outcome",
          createdAt: str(c.createdAt),
        };
      })
      .filter((c) => c.id),
  };
}

export function readSellerBalance(raw: unknown): SellerBalance {
  const r = rec(raw);
  return {
    enabled: r.enabled === true,
    franchiseSeller: str(r.status) === "ok",
    currentMonthCents: num(r.currentMonthCents),
    nextMonthCents: num(r.nextMonthCents),
    thirdMonthCents: num(r.thirdMonthCents),
    releasedCents: num(r.releasedCents),
    debtCents: Math.max(0, num(r.debtCents)),
  };
}

export function readSaleSplitMonth(raw: unknown): SaleSplitMonth {
  const r = rec(raw);
  const t = rec(r.totals);
  return {
    enabled: r.enabled === true,
    grossCents: num(t.grossCents),
    taxCents: num(t.taxCents),
    lsxCents: num(t.lsxCents),
    sellerCents: num(t.sellerCents),
    franchiseNetCents: num(t.franchiseNetCents),
    yattaCents: num(t.yattaCents),
    count: num(t.count),
  };
}

export function readFranchiseBalance(raw: unknown): FranchiseBalance {
  const r = rec(raw);
  const entries = (Array.isArray(r.entries) ? r.entries : []).map((item) => {
    const e = rec(item);
    return {
      id: str(e.id) ?? "",
      kind: str(e.kind) ?? "",
      amountCents: num(e.amountCents),
      createdAt: str(e.createdAt),
      description: str(e.description),
      saleLabel: str(e.saleLabel),
    };
  });
  return { balanceCents: num(r.balanceCents), entries: entries.filter((e) => e.id) };
}

const readPayoutSummary = (e: Record<string, unknown>): PayoutSummary => ({
  id: str(e.id) ?? "",
  beneficiaryName: str(e.beneficiaryName) ?? "Sem nome",
  amountCents: num(e.amountCents),
  kind: str(e.kind) ?? "",
  createdAt: str(e.createdAt),
});

export function readPendingPayouts(raw: unknown): PendingPayout[] {
  const r = rec(raw);
  return (Array.isArray(r.items) ? r.items : [])
    .map((item) => readPayoutSummary(rec(item)))
    .filter((item) => item.id);
}

export function readPayoutAttention(raw: unknown): PayoutAttention {
  const r = rec(raw);
  const stuck = (Array.isArray(r.stuck) ? r.stuck : []).map((item) => {
    const e = rec(item);
    return {
      ...readPayoutSummary(e),
      failureReason: str(e.failureReason) ?? "O banco não deu uma resposta segura.",
      providerPayoutId: str(e.providerPayoutId) || null,
      providerStatus: str(e.providerStatus) || null,
      // Sem a informação, pede a confirmação: é o lado seguro.
      failedNeedsConfirmation: e.failedNeedsConfirmation !== false,
      idempotencyKey: str(e.idempotencyKey) || null,
      // Sem a informação, trata como própria: o banco recusa de qualquer jeito.
      ownPayout: e.ownPayout !== false,
    };
  });
  const parked = (Array.isArray(r.parked) ? r.parked : []).map((item) => {
    const e = rec(item);
    return {
      ...readPayoutSummary(e),
      parkedReason: str(e.parkedReason) ?? "",
      beneficiaryUserId: str(e.beneficiaryUserId) ?? "",
      ownPayout: e.ownPayout !== false,
    };
  });
  const failed = (Array.isArray(r.failed) ? r.failed : []).map((item) => {
    const e = rec(item);
    return {
      ...readPayoutSummary(e),
      failureReason: str(e.failureReason) ?? "O banco não concluiu esta transferência.",
      providerPayoutId: str(e.providerPayoutId) || null,
      providerStatus: str(e.providerStatus) || null,
      keyOpenUntil: str(e.keyOpenUntil) || null,
      ownPayout: e.ownPayout !== false,
    };
  });
  const sourceAccounts = (Array.isArray(r.sourceAccounts) ? r.sourceAccounts : []).map((item) => {
    const e = rec(item);
    return { provider: str(e.provider) ?? "", environment: str(e.environment) ?? "" };
  });
  return {
    stuck: stuck.filter((e) => e.id),
    parked: parked.filter((e) => e.id),
    failed: failed.filter((e) => e.id),
    sourceAccounts: sourceAccounts.filter((e) => e.provider && e.environment),
  };
}

export function readChargeReviews(raw: unknown): ChargeReview[] {
  const r = rec(raw);
  return (Array.isArray(r.items) ? r.items : [])
    .map((item) => {
      const e = rec(item);
      return {
        id: str(e.id) ?? "",
        amountCents: num(e.amountCents),
        dueDate: str(e.dueDate),
        method: str(e.method) ?? "",
        reviewReason: str(e.reviewReason) ?? "",
        externalReference: str(e.externalReference) ?? "",
        externalChargeId: str(e.externalChargeId) || null,
      };
    })
    .filter((item) => item.id);
}

const onlyDigits = (value: string) => value.replace(/\D/g, "");

/** Confere o formato da chave antes de enviar. Devolve a mensagem de erro, ou null se estiver certa. */
export function validatePixKey(type: PixKeyType, value: string): string | null {
  const key = value.trim();
  if (!key) return "Informe a chave Pix.";
  if (type === "cpf") return onlyDigits(key).length === 11 ? null : "O CPF precisa ter 11 números.";
  if (type === "cnpj")
    return onlyDigits(key).length === 14 ? null : "O CNPJ precisa ter 14 números.";
  if (type === "phone") {
    const digits = onlyDigits(key);
    return digits.length === 11 || digits.length === 13
      ? null
      : "Use o celular com DDD, por exemplo 11 91234-5678.";
  }
  if (type === "email")
    return /^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(key) ? null : "Digite um e-mail válido.";
  return /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(key)
    ? null
    : "A chave aleatória tem o formato 123e4567-e89b-12d3-a456-426614174000.";
}

export function validateApprovalReason(reason: string) {
  return reason.trim().length >= 5 ? null : "Escreva o motivo (pelo menos 5 letras).";
}

/** Número do lançamento ou da cobrança: uma palavra só, como o banco grava. */
export function validateExternalId(value: string) {
  return /^\S{1,255}$/.test(value.trim()) ? null : "Informe o número, sem espaços.";
}

export async function fetchBankAccount(): Promise<BankAccount> {
  return readBankAccount(await rpc("eva_bank_my_account"));
}

export async function savePixKey(type: PixKeyType, value: string) {
  const key = value.trim();
  await rpc("eva_bank_my_pix_key_set", {
    p_pix_key: type === "cpf" || type === "cnpj" || type === "phone" ? onlyDigits(key) : key,
    p_pix_key_type: PIX_KEY_TYPE_TO_API[type],
  });
}

export async function fetchFranchiseBalance(empresaId: string): Promise<FranchiseBalance> {
  return readFranchiseBalance(await rpc("eva_franchise_balance", { p_empresa_id: empresaId }));
}

export async function fetchSellerBalance(empresaId: string): Promise<SellerBalance> {
  return readSellerBalance(await rpc("eva_seller_balance_boxes", { p_empresa_id: empresaId }));
}

export async function fetchSaleSplitMonth(empresaId: string): Promise<SaleSplitMonth> {
  return readSaleSplitMonth(await rpc("eva_sale_split_month", { p_empresa_id: empresaId }));
}

export async function fetchPendingPayouts(empresaId: string): Promise<PendingPayout[]> {
  return readPendingPayouts(await rpc("eva_payout_pending_list", { p_empresa_id: empresaId }));
}

export async function approvePayout(payoutId: string, reason: string) {
  await rpc("eva_payout_approve", { p_payout_id: payoutId, p_reason: reason.trim() });
}

export async function fetchPayoutAttention(empresaId: string): Promise<PayoutAttention> {
  return readPayoutAttention(await rpc("eva_payout_attention_list", { p_empresa_id: empresaId }));
}

export async function resolvePayout(input: {
  id: string;
  resolution: PayoutResolution;
  reason: string;
  externalId: string;
  confirmed: boolean;
}) {
  await rpc("eva_payout_resolve", {
    p_payout_id: input.id,
    p_resolution: input.resolution,
    p_reason: input.reason.trim(),
    p_provider_payout_id: input.resolution === "paid" ? input.externalId.trim() : null,
    p_confirm_bank_outcome: input.resolution === "failed" && input.confirmed,
  });
}

/** Abre ordem nova para uma ordem que falhou ou parou; a nova volta para a aprovação. */
export async function reopenPayout(input: { id: string; reason: string; confirmed: boolean }) {
  await rpc("eva_payout_reopen", {
    p_payout_id: input.id,
    p_reason: input.reason.trim(),
    p_confirm_old_key_closed: input.confirmed,
  });
}

/** Registra a carteira aberta no banco e ativa a conta da pessoa. */
export async function registerPersonWallet(input: {
  empresaId: string;
  userId: string;
  account: SourceAccount;
  walletId: string;
  reason: string;
}) {
  await rpc("eva_bank_person_wallet_set", {
    p_empresa_id: input.empresaId,
    p_user_id: input.userId,
    p_provider: input.account.provider,
    p_environment: input.account.environment,
    p_wallet_id: input.walletId.trim(),
    p_reason: input.reason.trim(),
  });
}

export async function fetchChargeReviews(empresaId: string): Promise<ChargeReview[]> {
  return readChargeReviews(
    await rpc("eva_gateway_charge_review_list", { p_empresa_id: empresaId }),
  );
}

export async function resolveChargeReview(input: {
  id: string;
  resolution: ChargeResolution;
  reason: string;
  externalId: string;
}) {
  await rpc("eva_gateway_charge_review_resolve", {
    p_charge_id: input.id,
    p_resolution: input.resolution,
    p_reason: input.reason.trim(),
    p_external_charge_id: input.resolution === "OPEN" ? input.externalId.trim() : null,
  });
}
