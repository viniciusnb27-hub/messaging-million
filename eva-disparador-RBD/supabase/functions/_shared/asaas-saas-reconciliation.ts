// Conciliação SaaS do GestorFlow (migration 20261107100000): fatura gf-saas: cujo
// webhook se perdeu não fica em aberto com o dinheiro já recebido. A cada rodada do
// asaas-payment-inbox-worker, gestor.saas_invoices_to_reconcile entrega as faturas
// emitidas e ainda em aberto; a cobrança é lida no Asaas (GET, nada é escrito lá) e,
// se estiver paga, vai para a mesma gestor.saas_apply_payment_event do webhook, que
// confere conta, id da cobrança e valor. O webhook que chegar depois não muda nada.
//
// Mínima de propósito: só dá baixa. Vencida ou aguardando fica como está; apagada,
// estornada ou em chargeback é contada em "review" para uma pessoa conferir.
// Flag eva.gestor_saas_conciliacao desligada: lista vazia e nenhum GET.

import type { AsaasPayment } from "./gestor/asaas-client.ts";
import { classifyAsaasEvent } from "./gestor/asaas-webhook.ts";
import type { GfSaasPaymentEvent } from "./asaas-webhook-saas.ts";

export type SaasReconcileCandidate = {
  invoiceId: string;
  paymentId: string;
  billingAccountId: string;
  accountRef: string;
  environment: string;
};

export type SaasReconciliationDependencies = {
  candidates(limit: number): Promise<SaasReconcileCandidate[]>;
  readPayment(candidate: SaasReconcileCandidate): Promise<AsaasPayment>;
  /** Mesma RPC do webhook; devolve o recibo de gestor.saas_apply_payment_event. */
  apply(parameters: {
    target_account_ref: string;
    target_event: GfSaasPaymentEvent;
  }): PromiseLike<{ data: unknown; error: unknown }>;
  log?(entry: Record<string, unknown>): void;
};

export type SaasReconciliationReceipt = {
  checked: number;
  paid: number;
  unchanged: number;
  waiting: number;
  review: number;
  failed: number;
  externalEffects: false;
};

const BATCH = 20;
/** Determinístico: uma baixa por cobrança, mesmo com duas rodadas. */
export const SAAS_RECONCILE_EVENT_PREFIX = "gf_saas_reconcile_";

// Mesma regra do webhook: baixa no que chegar primeiro, CONFIRMED ou RECEIVED.
const SETTLED_EVENT_BY_STATUS = new Map([
  ["CONFIRMED", "PAYMENT_CONFIRMED"],
  ["RECEIVED", "PAYMENT_RECEIVED"],
  ["RECEIVED_IN_CASH", "PAYMENT_RECEIVED"],
  ["DUNNING_RECEIVED", "PAYMENT_RECEIVED"],
]);
const WAITING_STATUSES = new Set([
  "PENDING",
  "OVERDUE",
  "AWAITING_RISK_ANALYSIS",
  "DUNNING_REQUESTED",
]);

export type SaasReconcileDecision =
  | { kind: "apply"; event: GfSaasPaymentEvent }
  | { kind: "waiting" }
  | { kind: "review"; reason: string };

/** Decisão pura sobre uma cobrança lida no Asaas. */
export function saasReconcileDecision(
  candidate: SaasReconcileCandidate,
  payment: AsaasPayment,
): SaasReconcileDecision {
  const reference = `gf-saas:${candidate.invoiceId}`;
  if (payment.id !== candidate.paymentId || payment.externalReference !== reference) {
    return { kind: "review", reason: "payment_identity_mismatch" };
  }
  if (payment.deleted) return { kind: "review", reason: "payment_deleted" };
  if (WAITING_STATUSES.has(payment.status)) return { kind: "waiting" };
  const eventType = SETTLED_EVENT_BY_STATUS.get(payment.status);
  if (!eventType) return { kind: "review", reason: "payment_status_not_settled" };
  const valueCents = Number(payment.valueCents);
  if (!Number.isSafeInteger(valueCents)) return { kind: "review", reason: "payment_value_invalid" };
  const paymentDate =
    payment.paymentDate !== null && /^\d{4}-\d{2}-\d{2}$/.test(payment.paymentDate)
      ? payment.paymentDate
      : null;
  return {
    kind: "apply",
    event: {
      eventId: `${SAAS_RECONCILE_EVENT_PREFIX}${payment.id}`,
      eventType,
      paymentId: payment.id,
      paymentStatus: payment.status,
      valueCents,
      paymentDate,
      externalReference: reference,
      category: classifyAsaasEvent(eventType, payment.status),
    },
  };
}

/** Uma rodada limitada. Null sem fatura a conferir: o recibo do worker não muda. */
export async function runSaasReconciliation(
  dependencies: SaasReconciliationDependencies,
): Promise<SaasReconciliationReceipt | null> {
  const candidates = await dependencies.candidates(BATCH);
  if (candidates.length === 0) return null;
  const receipt: SaasReconciliationReceipt = {
    checked: 0,
    paid: 0,
    unchanged: 0,
    waiting: 0,
    review: 0,
    failed: 0,
    externalEffects: false,
  };
  for (const candidate of candidates) {
    receipt.checked += 1;
    const ids = { invoiceId: candidate.invoiceId, paymentId: candidate.paymentId };
    try {
      const decision = saasReconcileDecision(candidate, await dependencies.readPayment(candidate));
      if (decision.kind === "waiting") {
        receipt.waiting += 1;
        continue;
      }
      if (decision.kind === "review") {
        receipt.review += 1;
        dependencies.log?.({
          event: "gestor_saas_reconcile_review",
          reason: decision.reason,
          ...ids,
        });
        continue;
      }
      const { data, error } = await dependencies.apply({
        target_account_ref: candidate.accountRef,
        target_event: decision.event,
      });
      if (error) throw new Error("saas_reconcile_apply_failed");
      const applied = (data ?? {}) as { status?: unknown; outcome?: unknown };
      if (applied.status === "APPLIED" && applied.outcome === "PAID") {
        receipt.paid += 1;
        dependencies.log?.({ event: "gestor_saas_reconcile_paid", ...ids });
      } else if (applied.status === "DUPLICATE") {
        receipt.unchanged += 1;
      } else {
        // Valor ou cobrança que não confere: o evento fica em platform_saas_payment_events.
        receipt.review += 1;
        dependencies.log?.({
          event: "gestor_saas_reconcile_review",
          reason: typeof applied.outcome === "string" ? applied.outcome : "not_applied",
          ...ids,
        });
      }
    } catch {
      // A reserva da fatura espera a próxima conferência; as outras seguem.
      receipt.failed += 1;
      dependencies.log?.({ event: "gestor_saas_reconcile_failed", ...ids });
    }
  }
  return receipt;
}
