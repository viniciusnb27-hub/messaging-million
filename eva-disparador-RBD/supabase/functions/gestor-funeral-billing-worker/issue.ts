// Frente H19 / L19 (Cruzeiro do Sul): emissão automática no Asaas do
// boleto/Pix da mensalidade do plano.
//
// Rotina ISSUE_PLAN_GATEWAY_CHARGES (migration 202610200210), rodada pelo
// scheduled-jobs-worker (ou à mão pelo funeral-billing-worker):
//   1. gestor.plan_gateway_charge_candidates diz o que emitir hoje: só empresa
//      de planos com gateway ASAAS, só com a chave billing.create_external_charges
//      ligada (desligada = só conta, dryRun), mensalidades OPEN do motor
//      universal que vencem de hoje até hoje + X dias (X =
//      planRules.pricing.dueDate.sendDaysBefore; pendente = 5) e que ainda não
//      têm cobrança viva em gateway;
//   2. o valor sai do motor universal (command_create_universal_charge), com
//      chave de idempotência por mensalidade e vencimento;
//   3. a emissão é a mesma da segunda via (emitAsaasCharge): externalReference
//      flow:<organization_id>:<receivable_obligation_id>, que o webhook do
//      Asaas já reconhece e baixa por command_record_universal_payment;
//   4. o cliente Asaas é a pessoa titular da família (CPF por
//      reveal_person_cpf_ciphertext, finalidade ASAAS_CUSTOMER), com os avisos
//      do Asaas desligados (notificationDisabled): as mensagens saem pela EVA.
// Divisão do pagamento (split) continua desligada (chargeSplitRules).
//
// Nenhum dado pessoal, chave ou código de pagamento vai para o resultado: só
// ids, contagens e mensagens genéricas. Arquivo sem imports remotos para os
// testes rodarem sem rede.

// No EVA a emissão passa pela interface do gateway (payment-gateway.ts): o
// adapter da organização (hoje só o ASAAS emite) com a credencial do Vault dela.
import {
  LOCAL_OPEN_CHARGE_STATUSES,
  type PaymentMethod,
  PaymentRoutingError,
  type ProviderContext,
  providerContext,
  type ResolvedPaymentGateway,
  resolvePaymentGateway,
  type ServiceClientLike,
} from "../_shared/gestor/payment-gateway.ts";

export const ISSUE_PLAN_GATEWAY_CHARGES = "ISSUE_PLAN_GATEWAY_CHARGES";

// Boleto do Asaas (com Pix no mesmo boleto quando a conta tem chave Pix). A
// forma de pagamento padrão da Luto ainda não foi definida pelo cliente.
export const PLAN_GATEWAY_METHOD: PaymentMethod = "BOLETO";

// Erro do lado do banco ao montar a cobrança local (mensalidade fechada,
// cobrança aberta com outro valor etc.): sem nova tentativa automática.
export class PlanChargeError extends Error {
  readonly retryable = false;
  constructor(message: string) {
    super(message);
    this.name = "PlanChargeError";
  }
}

export interface PlanGatewayCandidate {
  obligationId: string;
  billingAgreementId: string;
  agreementNumber: string;
  description: string;
  sequence: number;
  dueDate: string;
  payerPersonId: string | null;
}

export interface PlanGatewayCandidates {
  planTenant: boolean;
  gateway: string | null;
  skipped: string | null;
  externalChargesEnabled: boolean;
  splitEnabled: boolean;
  leadDays: number | null;
  leadDaysPending: boolean;
  today: string | null;
  until: string | null;
  dryRun: boolean;
  opened: number;
  wouldIssue: number;
  candidates: PlanGatewayCandidate[];
}

export interface LocalPlanCharge {
  chargeId: string;
  amountCents: bigint;
  duplicate: boolean;
}

export interface CreateLocalPlanChargeInput {
  organizationId: string;
  obligationId: string;
  method: PaymentMethod;
  asOfDate: string;
  chargeDueDate: string;
  idempotencyKey: string;
}

export interface FuneralBillingDeps {
  loadCandidates(organizationId: string): Promise<PlanGatewayCandidates>;
  resolveGateway(organizationId: string): Promise<ResolvedPaymentGateway>;
  createLocalCharge(input: CreateLocalPlanChargeInput): Promise<LocalPlanCharge>;
  // Status da cobrança local (charges.status).
  chargeStatus(chargeId: string): Promise<string>;
  providerContext(gateway: ResolvedPaymentGateway): ProviderContext;
}

export type PlanGatewayItemOutcome =
  | "ISSUED"
  | "REUSED"
  | "CHARGE_CLOSED"
  | "FAILED"
  | "RETRY_LATER";

export interface PlanGatewayItemResult {
  obligationId: string;
  outcome: PlanGatewayItemOutcome;
  chargeId?: string;
  externalId?: string;
  message?: string;
}

export interface PlanGatewayIssueSummary {
  jobType: typeof ISSUE_PLAN_GATEWAY_CHARGES;
  status: "SKIPPED" | "DRY_RUN" | "DONE";
  reason?: string;
  leadDays: number | null;
  leadDaysPending: boolean;
  today: string | null;
  opened: number;
  wouldIssue: number;
  issued: number;
  reused: number;
  failed: number;
  retryLater: number;
  closed: number;
  splitEnabled: boolean;
  items: PlanGatewayItemResult[];
}

function asRecord(value: unknown): Record<string, unknown> {
  return value && typeof value === "object" && !Array.isArray(value)
    ? (value as Record<string, unknown>)
    : {};
}

function text(value: unknown): string | null {
  return typeof value === "string" && value ? value : null;
}

function day(value: unknown): string | null {
  const raw = String(value ?? "").slice(0, 10);
  return /^\d{4}-\d{2}-\d{2}$/.test(raw) ? raw : null;
}

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

// Resultado de gestor.plan_gateway_charge_candidates. Item malformado é
// descartado (nunca emitido às cegas).
export function parsePlanGatewayCandidates(data: unknown): PlanGatewayCandidates {
  const row = asRecord(data);
  const candidates: PlanGatewayCandidate[] = [];
  for (const raw of Array.isArray(row.candidates) ? row.candidates : []) {
    const item = asRecord(raw);
    const obligationId = text(item.obligationId);
    const dueDate = day(item.dueDate);
    if (!obligationId || !UUID.test(obligationId) || !dueDate) continue;
    const payer = text(item.payerPersonId);
    candidates.push({
      obligationId: obligationId.toLowerCase(),
      billingAgreementId: String(item.billingAgreementId ?? ""),
      agreementNumber: String(item.agreementNumber ?? ""),
      description: String(item.description ?? ""),
      sequence: Number(item.sequence ?? 0),
      dueDate,
      payerPersonId: payer && UUID.test(payer) ? payer : null,
    });
  }
  const lead = Number(row.leadDays);
  return {
    planTenant: row.planTenant === true,
    gateway: text(row.gateway),
    skipped: text(row.skipped),
    externalChargesEnabled: row.externalChargesEnabled === true,
    splitEnabled: row.splitEnabled === true,
    leadDays: Number.isInteger(lead) ? lead : null,
    leadDaysPending: row.leadDaysPending === true,
    today: day(row.today),
    until: day(row.until),
    // Na dúvida, não emite.
    dryRun: row.dryRun !== false || row.externalChargesEnabled !== true,
    opened: Number(row.opened ?? 0) || 0,
    wouldIssue: Number(row.wouldIssue ?? candidates.length) || 0,
    candidates,
  };
}

// Uma cobrança local por mensalidade e vencimento: rodar de novo (no mesmo
// dia ou no seguinte) devolve a mesma cobrança, e o Asaas reaproveita a
// cobrança viva pelo externalReference.
export function planGatewayChargeKey(obligationId: string, dueDate: string): string {
  return `plan-gateway:${obligationId}:${dueDate}`;
}

export function planGatewayChargeDescription(candidate: PlanGatewayCandidate): string {
  const parts = [candidate.agreementNumber, candidate.description].map((part) => part.trim());
  return parts.filter(Boolean).join(" — ") || "Mensalidade do plano";
}

function emptySummary(
  candidates: PlanGatewayCandidates,
  status: PlanGatewayIssueSummary["status"],
  reason?: string,
): PlanGatewayIssueSummary {
  return {
    jobType: ISSUE_PLAN_GATEWAY_CHARGES,
    status,
    ...(reason ? { reason } : {}),
    leadDays: candidates.leadDays,
    leadDaysPending: candidates.leadDaysPending,
    today: candidates.today,
    opened: candidates.opened,
    wouldIssue: candidates.wouldIssue,
    issued: 0,
    reused: 0,
    failed: 0,
    retryLater: 0,
    closed: 0,
    splitEnabled: candidates.splitEnabled,
    items: [],
  };
}

export async function issuePlanGatewayCharges(
  deps: FuneralBillingDeps,
  organizationId: string,
): Promise<PlanGatewayIssueSummary> {
  const plan = await deps.loadCandidates(organizationId);
  if (!plan.planTenant) return emptySummary(plan, "SKIPPED", plan.skipped ?? "NOT_PLAN_TENANT");
  if (plan.skipped) return emptySummary(plan, "SKIPPED", plan.skipped);
  if (plan.gateway !== "ASAAS") return emptySummary(plan, "SKIPPED", "GATEWAY_NOT_ASAAS");
  // Chave billing.create_external_charges desligada: só conta.
  if (plan.dryRun) return emptySummary(plan, "DRY_RUN", "EXTERNAL_CHARGES_SWITCH_OFF");

  const summary = emptySummary(plan, "DONE");
  if (plan.candidates.length === 0) return summary;

  const gateway = await deps.resolveGateway(organizationId);
  const provider = gateway.provider;
  if (gateway.gateway !== plan.gateway || !provider.external) {
    return emptySummary(plan, "SKIPPED", "GATEWAY_NOT_ASAAS");
  }
  if (!gateway.ready) {
    // Chave ligada sem credencial no Vault: falha visível no job_runs (não some calada).
    throw new Error(
      `Credenciais do ${provider.displayName} indisponíveis para emitir as mensalidades.`,
    );
  }
  const context = deps.providerContext(gateway);
  const today = plan.today ?? new Date().toISOString().slice(0, 10);

  for (const candidate of plan.candidates) {
    const item: PlanGatewayItemResult = {
      obligationId: candidate.obligationId,
      outcome: "FAILED",
    };
    summary.items.push(item);
    try {
      const chargeDueDate = provider.dueDateFor(candidate.dueDate, today);
      const idempotencyKey = planGatewayChargeKey(candidate.obligationId, candidate.dueDate);
      const local = await deps.createLocalCharge({
        organizationId,
        obligationId: candidate.obligationId,
        method: PLAN_GATEWAY_METHOD,
        asOfDate: today,
        chargeDueDate,
        idempotencyKey,
      });
      item.chargeId = local.chargeId;

      // Cobrança desta chave já encerrada (excluída no gateway, cancelada por
      // reemissão etc.): não ressuscita; fica para a equipe ver.
      const status = await deps.chargeStatus(local.chargeId);
      if (!LOCAL_OPEN_CHARGE_STATUSES.includes(status) || status === "EXPIRED") {
        item.outcome = "CHARGE_CLOSED";
        summary.closed += 1;
        continue;
      }

      const issued = await provider.issueCharge(context, {
        organizationId,
        receivableSource: "UNIVERSAL",
        receivableId: candidate.obligationId,
        chargeId: local.chargeId,
        method: PLAN_GATEWAY_METHOD,
        amountCents: local.amountCents,
        dueDate: chargeDueDate,
        idempotencyKey,
        lateFeeAlreadyApplied: false,
        counterpartyId: null,
        payerPersonId: candidate.payerPersonId,
        description: planGatewayChargeDescription(candidate),
      });
      item.externalId = issued.externalId;
      item.outcome = issued.reused ? "REUSED" : "ISSUED";
      if (issued.reused) summary.reused += 1;
      else summary.issued += 1;
    } catch (error) {
      if (error instanceof PaymentRoutingError || error instanceof PlanChargeError) {
        item.outcome = "FAILED";
        item.message = error.message;
        summary.failed += 1;
      } else if (provider.isRetryableFailure(error)) {
        // Rede/gateway fora: a próxima execução tenta de novo (a mensalidade
        // continua sem cobrança viva e volta como candidata).
        item.outcome = "RETRY_LATER";
        item.message = `${provider.displayName} indisponível; nova tentativa na próxima execução.`;
        summary.retryLater += 1;
      } else {
        item.outcome = "FAILED";
        item.message = `O ${provider.displayName} recusou a emissão. Confira o cadastro da família.`;
        summary.failed += 1;
      }
    }
  }
  return summary;
}

// ---------------------------------------------------------------------------
// Dependências reais (service_role)
// ---------------------------------------------------------------------------

export function supabaseFuneralBillingDeps(
  client: ServiceClientLike,
  encryptionKey: string,
): FuneralBillingDeps {
  return {
    async loadCandidates(organizationId) {
      const { data, error } = await client.rpc("plan_gateway_charge_candidates", {
        target_organization_id: organizationId,
        target_date: null,
        max_items: 200,
      });
      if (error) throw new Error("Não foi possível listar as mensalidades a emitir.");
      return parsePlanGatewayCandidates(data);
    },
    resolveGateway: (organizationId) => resolvePaymentGateway(client, organizationId),
    async createLocalCharge(input) {
      const { data, error } = await client.rpc("command_create_universal_charge", {
        input: {
          organizationId: input.organizationId,
          receivableObligationId: input.obligationId,
          method: input.method,
          asOfDate: input.asOfDate,
          chargeDueDate: input.chargeDueDate,
          idempotencyKey: input.idempotencyKey,
        },
      });
      if (error || !data) {
        throw new PlanChargeError("Não foi possível registrar a cobrança da mensalidade.");
      }
      const row = asRecord(data);
      const chargeId = text(row.chargeId);
      const amount = String(row.amountCents ?? "");
      if (!chargeId || !/^\d+$/.test(amount)) {
        throw new PlanChargeError("Cobrança da mensalidade sem identificador ou valor.");
      }
      return { chargeId, amountCents: BigInt(amount), duplicate: row.duplicate === true };
    },
    async chargeStatus(chargeId) {
      const { data, error } = await client
        .from("charges")
        .select("status")
        .eq("id", chargeId)
        .single();
      if (error || !data) throw new Error("Cobrança local não encontrada.");
      return String(data.status ?? "");
    },
    providerContext: (gateway) => providerContext(gateway, client, encryptionKey),
  };
}
