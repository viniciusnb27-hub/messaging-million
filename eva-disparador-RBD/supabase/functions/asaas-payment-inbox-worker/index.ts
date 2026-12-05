import { createServiceClient } from "../_shared/request-security.ts";
import {
  MOBIMEDICAL_ASAAS_INBOX_SCOPE,
  processAsaasPaymentInboxWithScopedAuthorization,
} from "../_shared/asaas-payment-inbox-worker.ts";
import { createAsaasInboxWorkerHandler } from "../_shared/asaas-payment-inbox-worker-handler.ts";
import { processClinicFinancialSyncBatch } from "../_shared/clinic-financial-sync-worker.ts";
import { getMedicalConfigFromEnv } from "../_shared/mobmedical.ts";
import { processClinicConsultationTerminals } from "../_shared/clinic-consultation-terminal-worker.ts";
import { resolveSingleProductionAsaasConnection } from "../_shared/asaas-webhook-auth.ts";
import { createClinicSuspensionReviewStore } from "../_shared/clinic-suspension-review-store.ts";
import { readClinicFinancialSyncConfig } from "../_shared/clinic-financial-sync-config.ts";
import { runContractProviderSteps } from "../_shared/finance-contract-provider.ts";
import { asaasEnvironment } from "../_shared/asaas-environment.ts";
import { isCheckoutEffectsEnabled } from "../_shared/finance-sale-checkout-command.ts";
import { openSubscriptionChargeProvider } from "../_shared/payments/subscription-charge-provider.ts";
import {
  processProductSaleProvisioning,
  productSaleCreatedUser,
  type ProductSaleProvisionItem,
} from "../_shared/product-sale.ts";
import {
  processProductSubscriptionInboxFromEnvironment,
  retryProductSubscriptionCancelsFromEnvironment,
} from "../_shared/product-subscription-inbox-worker.ts";
import { runAsaasReconciliation } from "../_shared/asaas-reconciliation.ts";
import {
  runSaasReconciliation,
  type SaasReconcileCandidate,
} from "../_shared/asaas-saas-reconciliation.ts";
import { AsaasClient } from "../_shared/gestor/asaas-client.ts";
import { asaasRuntimeToken } from "../_shared/asaas-runtime-token.ts";
import { runBillingDunning } from "../_shared/billing-dunning.ts";
import { createBillingDunningSender } from "../_shared/billing-dunning-delivery.ts";
import { runAsaasInstallmentEvents } from "../_shared/asaas-installment-events.ts";
import { runAsaasSubscriptionAnchors } from "../_shared/asaas-subscription-anchor.ts";
import { moveAsaasSubscriptionNextDueDate } from "../_shared/finance-patient-subscription.ts";
import { runClinicCourtesyLsxTickSafely, sha256Hex } from "../_shared/clinic-courtesy-lsx.ts";
import * as mobmedical from "../_shared/mobmedical.ts";
import {
  clinicLsxSyncPendingReason,
  runClinicLsxSyncRetryTick,
} from "../_shared/clinic-lsx-sync-retry.ts";

// This consumer is deliberately limited to the existing MobiMedical operation.
// It never creates provider accounts and never accepts tenant scope from a caller.
const CLINIC_SCOPE = {
  ...MOBIMEDICAL_ASAAS_INBOX_SCOPE,
};
// A bad clinic setting turns off only the LSX sync and is reported in the run
// receipt (clinicFinancialSync.configError); the Asaas payment posting always runs.
const clinicalSyncConfig = () =>
  readClinicFinancialSyncConfig((name) => Deno.env.get(name), CLINIC_SCOPE);

function authorized(request: Request): boolean {
  const expected = Deno.env.get("EVA_ASAAS_INBOX_WORKER_SECRET");
  const provided = request.headers.get("x-eva-internal-secret");
  return Boolean(
    expected && provided && expected.length === provided.length && expected === provided,
  );
}

// `verify_jwt=false` is intentional: this is a scheduler-only Function with a
// separate internal secret. It has no browser route and does not accept input.
Deno.serve(
  createAsaasInboxWorkerHandler({
    authorize: authorized,
    // Off unless EVA_ASAAS_RECONCILIATION_MODE=observe|repair. Reads Asaas
    // (payments received in 48 h, webhook state); never writes to it.
    reconcile: async () => {
      const service = createServiceClient();
      return await runAsaasReconciliation({
        service,
        env: (name) => Deno.env.get(name),
        resolveConnection: resolveSingleProductionAsaasConnection,
        token: async () => {
          const { data, error } = await asaasRuntimeToken(service);
          return error ? null : data;
        },
      });
    },
    // Off unless the database flag eva.gestor_saas_conciliacao is on (empty list,
    // no Asaas read). Reads the invoice's own Yatta account; never writes to it.
    saasReconcile: async () => {
      const service = createServiceClient();
      // O schema gestor não é exposto no PostgREST: as RPCs passam pelos wrappers public
      // (service_role) da migration 20261110391000.
      return await runSaasReconciliation({
        candidates: async (limit) => {
          const { data, error } = await service.rpc("eva_gestor_saas_invoices_to_reconcile", {
            max_rows: limit,
          });
          if (error) throw error;
          return (data ?? []) as SaasReconcileCandidate[];
        },
        readPayment: async (candidate) => {
          const { data, error } = await service
            .schema("public")
            .rpc("eva_billing_account_runtime_secret", {
              p_billing_account_id: candidate.billingAccountId,
              p_environment: candidate.environment,
            });
          if (error) throw error;
          const record = data as { apiKey?: unknown } | null;
          if (!record || typeof record.apiKey !== "string") {
            throw new Error("saas_reconcile_credential_unavailable");
          }
          return await new AsaasClient({
            apiKey: record.apiKey,
            environment: candidate.environment === "production" ? "PRODUCTION" : "SANDBOX",
          }).getPayment(candidate.paymentId);
        },
        apply: (parameters) => service.rpc("eva_gestor_saas_apply_payment_event", parameters),
        log: (entry) => console.warn(JSON.stringify(entry)),
      });
    },
    // Off unless EVA_ASAAS_INSTALLMENT_EVENTS_MODE=apply. Database only:
    // stored OVERDUE marks the pending installment, DELETED opens a review.
    installmentEvents: async () =>
      await runAsaasInstallmentEvents({
        service: createServiceClient(),
        env: (name) => Deno.env.get(name),
        empresaId: CLINIC_SCOPE.empresaId,
      }),
    // Off unless EVA_BILLING_DUNNING_MODE=plan|send and the company flag
    // eva.billing_dunning is on. Template messages only; WhatsApp still passes
    // the global effect gate.
    dunning: async () => {
      const service = createServiceClient();
      return await runBillingDunning({
        service,
        env: (name) => Deno.env.get(name),
        empresaId: CLINIC_SCOPE.empresaId,
        send: createBillingDunningSender(service),
      });
    },
    process: async () => {
      // Scope resolution remains server-side and occurs before the helper's RPC.
      return await processAsaasPaymentInboxWithScopedAuthorization(
        createServiceClient(),
        Deno.env.get("EVA_ASAAS_INBOX_WORKER_SCOPED_AUTHORIZATION"),
        resolveSingleProductionAsaasConnection,
      );
    },
    // The daily post-paid issue (database only) always runs. Subscription
    // cancel, fine/post-paid PIX and their receipts stay off unless the
    // checkout effect permit names MobiMedical and the singleton production
    // connection resolves.
    contractSteps: async () =>
      await runContractProviderSteps({
        service: createServiceClient(),
        env: Deno.env.toObject(),
        resolveConnection: resolveSingleProductionAsaasConnection,
      }),
    // Off unless the flag eva.cobranca_ancora_pagamento is on, the checkout effect
    // permit names MobiMedical and the singleton production connection resolves.
    subscriptionAnchors: async () => {
      const service = createServiceClient();
      return await runAsaasSubscriptionAnchors({
        service,
        effectsEnabled: isCheckoutEffectsEnabled(
          Deno.env.toObject(),
          CLINIC_SCOPE.empresaId,
          "MOBIMEDICAL",
        ),
        empresaId: CLINIC_SCOPE.empresaId,
        accountRef:
          resolveSingleProductionAsaasConnection(CLINIC_SCOPE.empresaId)?.accountRef ?? null,
        token: async () => {
          const { data, error } = await asaasRuntimeToken(service);
          return !error && typeof data === "string" ? data : null;
        },
        move: (task) => moveAsaasSubscriptionNextDueDate(task),
      });
    },
    // MobiPedidos subscriptions: off, with no RPC and no key in the run receipt,
    // unless the server environment names the exact scope. The paid plan is
    // applied only after PAYMENT_RECEIVED. Unconfirmed cancellations are retried
    // at the provider only under the checkout permit, as in the Edge.
    productSteps: async () => {
      const service = createServiceClient();
      const authorization = Deno.env.get("EVA_MOBIPEDIDOS_ASAAS_INBOX_AUTHORIZATION");
      const receipt = await processProductSubscriptionInboxFromEnvironment(
        service,
        authorization,
        resolveSingleProductionAsaasConnection,
      );
      if (!receipt) return null;
      const cancellations = await retryProductSubscriptionCancelsFromEnvironment(
        {
          service,
          effectsEnabled: (empresaId) =>
            isCheckoutEffectsEnabled(Deno.env.toObject(), empresaId, "MOBIPEDIDOS"),
          openProvider: (route, subscriptionKey) =>
            openSubscriptionChargeProvider(service, route, asaasEnvironment(), subscriptionKey),
        },
        authorization,
        resolveSingleProductionAsaasConnection,
      );
      // Vendas pagas viram loja. Off sem EVA_MOBIPEDIDOS_SALE_ENABLED; o banco ainda exige a flag.
      const provisioning =
        Deno.env.get("EVA_MOBIPEDIDOS_SALE_ENABLED") === "true"
          ? await processProductSaleProvisioning({
              due: async (limit) => {
                const { data, error } = await service.rpc("eva_product_sale_provision_due", {
                  p_limit: limit,
                });
                if (error) throw new Error("product_sale_provision_unavailable");
                return ((data as { items?: unknown } | null)?.items ??
                  []) as ProductSaleProvisionItem[];
              },
              createUser: async (item) => {
                return productSaleCreatedUser(
                  await service.auth.admin.createUser({
                    email: item.email,
                    email_confirm: true,
                    user_metadata: { full_name: item.name },
                    app_metadata: { eva_product_sale: item.saleKey },
                  }),
                );
              },
              bindUser: async (saleKey, userId) => {
                const { data, error } = await service.rpc("eva_product_sale_provision_bind_user", {
                  p_sale_id: saleKey,
                  p_user_id: userId,
                });
                if (error) throw new Error("product_sale_provision_unavailable");
                const adminUserId = (data as { adminUserId?: unknown } | null)?.adminUserId;
                return typeof adminUserId === "string" ? adminUserId : null;
              },
              apply: async (saleKey) => {
                const { error } = await service.rpc("eva_product_sale_provision_apply", {
                  p_sale_id: saleKey,
                });
                if (error) throw new Error("product_sale_provision_unavailable");
              },
              fail: async (saleKey, code) => {
                const { error } = await service.rpc("eva_product_sale_provision_fail", {
                  p_sale_id: saleKey,
                  p_code: code,
                });
                if (error) throw new Error("product_sale_provision_unavailable");
              },
            })
          : null;
      return {
        ...receipt,
        ...(cancellations ? { cancellations } : {}),
        ...(provisioning ? { provisioning } : {}),
      };
    },
    afterProcess: async () => {
      const config = clinicalSyncConfig();
      if (!config.enabled) {
        if (config.error)
          console.error(
            JSON.stringify({
              level: "error",
              event: "clinic_financial_sync_off",
              function: "asaas-payment-inbox-worker",
              reason_code: /^[a-z0-9_]{2,80}$/.test(config.error) ? config.error : "config_error",
            }),
          );
        // G1 (20261120700000): env off or bad config leaves paid lives without LSX
        // access; behind eva.lsx_sync_retentativa they become a pendência and one
        // Diretoria alert. Null (flag off or failure) keeps the receipt unchanged.
        const lsxSyncRetry = await runClinicLsxSyncRetryTick(
          createServiceClient,
          CLINIC_SCOPE,
          clinicLsxSyncPendingReason(config),
        );
        return {
          claimed: 0,
          verified: 0,
          unknown: 0,
          superseded: 0,
          externalEffects: false,
          ...(config.error ? { configError: config.error } : {}),
          ...(lsxSyncRetry ? { lsxSyncRetry } : {}),
        };
      }
      const service = createServiceClient();
      const consultationHistory = await processClinicConsultationTerminals(
        {
          service: { rpc: async (name, parameters) => await service.rpc(name, parameters) },
          resolveConfig: async (record) => getMedicalConfigFromEnv(record.providerBaseUrl),
        },
        CLINIC_SCOPE,
      );
      let financialSync: Awaited<ReturnType<typeof processClinicFinancialSyncBatch>>;
      try {
        financialSync = await processClinicFinancialSyncBatch(
          {
            service: { rpc: async (name, parameters) => await service.rpc(name, parameters) },
            resolveConfig: async (record) => getMedicalConfigFromEnv(record.providerBaseUrl),
            // LSX 403s and manual-review suspensions become C-Level items.
            suspensionReviews: createClinicSuspensionReviewStore(service),
          },
          {
            ...CLINIC_SCOPE,
            suspension: config.suspension,
          },
        );
      } catch (error) {
        // The run stays loud (503); the rows still pending are registered first.
        await runClinicLsxSyncRetryTick(
          service,
          CLINIC_SCOPE,
          clinicLsxSyncPendingReason(config, { failed: true }),
        );
        throw error;
      }
      // Rows LSX refused now (UNKNOWN, retried by the database backoff) or still
      // waiting become pendências; null keeps the receipt unchanged.
      const lsxSyncRetry = await runClinicLsxSyncRetryTick(
        service,
        CLINIC_SCOPE,
        clinicLsxSyncPendingReason(config, { unknown: financialSync.unknown }),
      );
      // Cortesia da Diretoria (20261026200100): retries and expiry of the LSX jobs of
      // imported patients the reconciliation above does not reach yet.
      const courtesyLsx = await runClinicCourtesyLsxTickSafely(
        {
          service: { rpc: async (name, parameters) => await service.rpc(name, parameters) },
          sha256Hex,
          lsxFor: (base) => {
            const cfg = getMedicalConfigFromEnv(base);
            return {
              page: (page) => mobmedical.filterPatients({ page, page_size: 50 }, cfg),
              filterByCpf: (cpf) => mobmedical.filterPatients({ cpf, page: 1, page_size: 50 }, cfg),
              update: (body) =>
                mobmedical.updatePatient(body as mobmedical.UpdatePatientInput, cfg, "PATCH"),
              toggle: (body) => mobmedical.togglePatientStatus(body, cfg),
            };
          },
        },
        { ...CLINIC_SCOPE, suspension: config.suspension },
      );
      return {
        ...financialSync,
        consultationHistory,
        courtesyLsx,
        ...(lsxSyncRetry ? { lsxSyncRetry } : {}),
      };
    },
  }),
);
