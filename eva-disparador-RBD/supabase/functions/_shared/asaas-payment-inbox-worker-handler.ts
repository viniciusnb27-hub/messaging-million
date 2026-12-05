import type { ClinicCourtesyLsxReport } from "./clinic-courtesy-lsx.ts";
import type { ClinicLsxSyncRetryReceipt } from "./clinic-lsx-sync-retry.ts";
import type { AsaasInboxWorkerReceipt } from "./asaas-payment-inbox-worker.ts";
import type { ContractProviderReceipt } from "./finance-contract-provider.ts";
import type { AsaasReconciliationReceipt } from "./asaas-reconciliation.ts";
import type { BillingDunningReceipt } from "./billing-dunning.ts";
import type { AsaasInstallmentEventsReceipt } from "./asaas-installment-events.ts";
import { failureLogger, failureReason } from "./failure-log.ts";

const fail = failureLogger("asaas-payment-inbox-worker");

export type AsaasInboxWorkerHandlerDependencies = {
  authorize(request: Request): boolean;
  process(): Promise<AsaasInboxWorkerReceipt>;
  afterProcess?(): Promise<{
    claimed: number;
    verified: number;
    unknown: number;
    superseded: number;
    externalEffects: boolean;
    /** Clinic sync settings are invalid: only the LSX sync is off this run. */
    configError?: string;
    consultationHistory?: {
      checked: number;
      finished: number;
      canceled: number;
      open: number;
      unknown: number;
      externalEffects: false;
    };
    /** Cortesia da Diretoria LSX jobs (20261026200100); never fails the run. */
    courtesyLsx?: ClinicCourtesyLsxReport;
    /** LSX sync pendências and Diretoria alert (eva.lsx_sync_retentativa); absent when off. */
    lsxSyncRetry?: ClinicLsxSyncRetryReceipt;
  }>;
  /** Contract provider steps (subscription cancel, fine/invoice PIX). */
  contractSteps?(): Promise<ContractProviderReceipt>;
  /**
   * MobiPedidos product subscriptions. The inbox part is database only; the
   * retry of unconfirmed cancellations calls the provider under the checkout
   * permit. Null when EVA_MOBIPEDIDOS_ASAAS_INBOX_AUTHORIZATION is absent: the
   * run receipt is then exactly the one without this step.
   */
  productSteps?(): Promise<Record<string, unknown> | null>;
  /**
   * Asaas x EVA reconciliation (read-only on Asaas). Runs before posting so
   * a payment the webhook missed is posted in this same run.
   */
  reconcile?(): Promise<AsaasReconciliationReceipt>;
  /**
   * WhatsApp dunning (régua de cobrança). Runs after posting so a payment
   * received in this run is never charged again.
   */
  dunning?(): Promise<BillingDunningReceipt>;
  /**
   * PAYMENT_OVERDUE / PAYMENT_DELETED on the installment. Runs after posting
   * (a payment received in this run wins) and before dunning (which then
   * sees the overdue status).
   */
  installmentEvents?(): Promise<AsaasInstallmentEventsReceipt>;
  /**
   * GestorFlow SaaS invoices whose webhook was lost (read-only on Asaas). Null
   * when nothing is due, so the run receipt is the one without this step.
   */
  saasReconcile?(): Promise<Record<string, unknown> | null>;
  /**
   * Moves the Asaas due date of subscriptions anchored on the first payment.
   * Runs after posting, which fills the queue. Null when flag, permit or queue
   * leave nothing to do: the run receipt is then the one without this step.
   */
  subscriptionAnchors?(): Promise<Record<string, unknown> | null>;
};

const json = (status: number, body: Record<string, unknown>) =>
  new Response(JSON.stringify(body), {
    status,
    headers: { "content-type": "application/json", "cache-control": "no-store" },
  });

/** Internal scheduler entrypoint. It has no browser/CORS path and no payload. */
export function createAsaasInboxWorkerHandler(dependencies: AsaasInboxWorkerHandlerDependencies) {
  return async (request: Request): Promise<Response> => {
    if (request.method !== "POST") {
      fail("asaas_inbox_worker_rejected", "method_not_allowed", { status: 405 });
      return json(405, { error: "method_not_allowed" });
    }
    if (!dependencies.authorize(request)) {
      fail("asaas_inbox_worker_rejected", "internal_auth_required", { status: 401 });
      return json(401, { error: "internal_auth_required" });
    }
    // Which step failed: the 503 body is always the same, the log is not.
    let stage = "payment_posting";
    try {
      // Isolated: a failed reconciliation never blocks the webhook's events.
      let reconciliation: Record<string, unknown> | null = null;
      if (dependencies.reconcile) {
        try {
          reconciliation = await dependencies.reconcile();
        } catch {
          reconciliation = { error: "asaas_reconciliation_unavailable", externalEffects: false };
        }
      }
      const financial = await dependencies.process();
      // Isolated from canonical posting and the clinical projection: a failed
      // contract step is reported and retried on the next run, never a 503.
      let contract: Record<string, unknown> | null = null;
      if (dependencies.contractSteps) {
        try {
          contract = await dependencies.contractSteps();
        } catch (error) {
          fail("asaas_inbox_contract_steps_failed", failureReason(error, "contract_steps_failed"));
          contract = { error: "contract_provider_steps_unavailable", externalEffects: false };
        }
      }
      // MobiPedidos subscriptions, isolated the same way. Runs before the
      // installment step so an OVERDUE/DELETED of a product subscription is
      // already marked as such when that step reads the held events.
      let product: Record<string, unknown> | null = null;
      if (dependencies.productSteps) {
        try {
          product = await dependencies.productSteps();
        } catch (error) {
          fail(
            "asaas_inbox_product_steps_failed",
            failureReason(error, "product_subscription_steps_failed"),
            {
              message:
                "Não consegui processar as assinaturas do MobiPedidos nesta rodada; os eventos continuam na fila e a próxima rodada tenta de novo. Os pagamentos da MobiMedical seguem normalmente.",
            },
          );
          product = { error: "product_subscription_steps_unavailable", externalEffects: false };
        }
      }
      // Isolated: the queue keeps the row and the next run retries it.
      let subscriptionAnchors: Record<string, unknown> | null = null;
      if (dependencies.subscriptionAnchors) {
        try {
          subscriptionAnchors = await dependencies.subscriptionAnchors();
        } catch (error) {
          fail(
            "asaas_inbox_subscription_anchors_failed",
            failureReason(error, "subscription_anchors_failed"),
            {
              message:
                "Não consegui mover o vencimento das assinaturas ancoradas no Asaas nesta rodada. A fila guarda os pedidos e a próxima rodada tenta de novo.",
            },
          );
          subscriptionAnchors = {
            error: "subscription_anchors_unavailable",
            externalEffects: false,
          };
        }
      }
      // Isolated: the events stay in the inbox and the next run retries them.
      let installmentEvents: Record<string, unknown> | null = null;
      if (dependencies.installmentEvents) {
        try {
          installmentEvents = await dependencies.installmentEvents();
        } catch (error) {
          fail(
            "asaas_inbox_installment_events_failed",
            failureReason(error, "installment_events_failed"),
          );
          installmentEvents = { error: "installment_events_unavailable", externalEffects: false };
        }
      }
      // Isolated like the contract steps: a failed dunning tick is reported
      // and retried on the next run.
      let dunning: Record<string, unknown> | null = null;
      if (dependencies.dunning) {
        try {
          dunning = await dependencies.dunning();
        } catch (error) {
          fail(
            "asaas_inbox_billing_dunning_failed",
            failureReason(error, "billing_dunning_failed"),
          );
          dunning = { error: "billing_dunning_unavailable", externalEffects: false };
        }
      }
      // Isolated: its own invoices, never the EVA inbox.
      let saasReconciliation: Record<string, unknown> | null = null;
      if (dependencies.saasReconcile) {
        try {
          saasReconciliation = await dependencies.saasReconcile();
        } catch (error) {
          fail(
            "asaas_inbox_saas_reconciliation_failed",
            failureReason(error, "saas_reconciliation_failed"),
            {
              message:
                "Não consegui conferir no Asaas as faturas SaaS do GestorFlow nesta rodada; elas continuam em aberto e a próxima rodada tenta de novo. Os pagamentos da EVA seguem normalmente.",
            },
          );
          saasReconciliation = {
            error: "gestor_saas_reconciliation_unavailable",
            externalEffects: false,
          };
        }
      }
      const contractEffects = contract?.externalEffects === true;
      const withContract = (body: Record<string, unknown>) => {
        const withSteps = contract
          ? {
              ...body,
              externalEffects: body.externalEffects === true || contractEffects,
              contractProviderSteps: contract,
            }
          : body;
        const withDunning = dunning
          ? {
              ...withSteps,
              externalEffects:
                withSteps.externalEffects === true || dunning.externalEffects === true,
              billingDunning: dunning,
            }
          : withSteps;
        const withInstallments = installmentEvents
          ? { ...withDunning, asaasInstallmentEvents: installmentEvents }
          : withDunning;
        const withReconciliation = reconciliation
          ? { ...withInstallments, asaasReconciliation: reconciliation }
          : withInstallments;
        const withSaas = saasReconciliation
          ? { ...withReconciliation, gestorSaasReconciliation: saasReconciliation }
          : withReconciliation;
        // Last, so the receipt without the MobiPedidos step is unchanged.
        const withProduct = product ? { ...withSaas, productSubscriptions: product } : withSaas;
        return subscriptionAnchors
          ? { ...withProduct, asaasSubscriptionAnchors: subscriptionAnchors }
          : withProduct;
      };
      if (!dependencies.afterProcess) return json(200, withContract(financial));
      stage = "clinic_financial_sync";
      const clinical = await dependencies.afterProcess();
      if (clinical.configError)
        fail("asaas_inbox_clinic_sync_off", failureReason(clinical.configError, "config_error"));
      if (clinical.unknown > 0)
        fail("asaas_inbox_clinic_sync_unknown", "lsx_outcome_unknown", {
          context: { unknown: clinical.unknown, claimed: clinical.claimed },
        });
      if (
        ![clinical.claimed, clinical.verified, clinical.unknown, clinical.superseded].every(
          (value) => Number.isSafeInteger(value) && value >= 0,
        ) ||
        typeof clinical.externalEffects !== "boolean"
      )
        throw new Error("clinic_financial_sync_receipt_invalid");
      return json(
        200,
        withContract({
          ...financial,
          externalEffects: clinical.externalEffects,
          clinicFinancialSync: clinical,
        }),
      );
    } catch (error) {
      fail("asaas_inbox_worker_failed", failureReason(error, "worker_exception"), {
        status: 503,
        context: { stage },
      });
      return json(503, { error: "asaas_inbox_worker_unavailable" });
    }
  };
}
