import {
  CLINIC_STATUS_TOGGLE_FORBIDDEN,
  CLINIC_SUSPENSION_REVIEW_REQUIRED,
  syncClinicFinancialPlan,
  type ClinicFinancialPlanInput,
  type ClinicSuspensionMode,
} from "./clinic-financial-plan-sync.ts";
import { failureReason, logFailure, prefixedReason } from "./failure-log.ts";

const MAX_BATCH = 25;
const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;
const HASH = /^[0-9a-f]{64}$/;
const PROVIDER_HOSTS = new Set([
  "portal.mobimedical.com.br",
  "mobimedicaltelemedicina.lsxmedical.com",
]);

type ClaimedRecord = Omit<ClinicFinancialPlanInput, "providerPatientId"> & {
  syncId: string;
  id: string;
  empresaId: string;
  productId: string;
  financialVersion: string;
  status: "CLAIMED" | "UNKNOWN";
  providerBaseUrl: string;
  defaultAgentId: string;
  providerPatientId: string;
  allowCreate: false;
};

type RpcClient = {
  rpc(name: string, args?: Record<string, unknown>): Promise<{ data: unknown; error: unknown }>;
};

/** PII-free C-Level review item for an LSX status change EVA could not make. */
export type ClinicSuspensionReview = {
  empresaId: string;
  productId: string;
  syncId: string;
  clientId: string;
  providerPatientId: string;
  financialStatus: ClaimedRecord["financialStatus"];
  financialVersion: string;
  issueCode:
    | "lsx_suspension_forbidden"
    | "lsx_reactivation_forbidden"
    | "lsx_suspension_manual_review";
  suspensionMode: ClinicSuspensionMode;
};

export type ClinicFinancialSyncWorkerDeps = {
  service: RpcClient;
  fetcher?: typeof fetch;
  resolveConfig: (record: ClaimedRecord) => Promise<{ base: string; token: string }>;
  /** Durable C-Level surface. Without it, a needed review fails the batch. */
  suspensionReviews?: {
    open(review: ClinicSuspensionReview): Promise<void>;
    resolve(review: Pick<ClinicSuspensionReview, "empresaId" | "syncId">): Promise<void>;
  };
};

export type ClinicFinancialSyncWorkerScope = {
  empresaId: string;
  productId: string;
  limit?: number;
  suspension?: ClinicSuspensionMode;
};

export type ClinicFinancialSyncWorkerResult = {
  claimed: number;
  verified: number;
  unknown: number;
  superseded: number;
  /** Claimed rows that failed validation and were isolated without stopping the batch. */
  invalid?: number;
  externalEffects: boolean;
  suspensionReviewsOpen?: number;
};

function fail(code: string): never {
  throw new Error(code);
}

function validCpf(value: unknown): value is string {
  if (typeof value !== "string" || !/^\d{11}$/.test(value) || /^(\d)\1{10}$/.test(value))
    return false;
  let sum = 0;
  for (let i = 0; i < 9; i++) sum += Number(value[i]) * (10 - i);
  let digit = (sum * 10) % 11;
  if (digit === 10) digit = 0;
  if (digit !== Number(value[9])) return false;
  sum = 0;
  for (let i = 0; i < 10; i++) sum += Number(value[i]) * (11 - i);
  digit = (sum * 10) % 11;
  if (digit === 10) digit = 0;
  return digit === Number(value[10]);
}

function approvedOrigin(value: unknown): value is string {
  if (typeof value !== "string") return false;
  try {
    const url = new URL(value);
    return (
      url.protocol === "https:" &&
      !url.username &&
      !url.password &&
      !url.port &&
      !url.search &&
      !url.hash &&
      url.pathname === "/" &&
      PROVIDER_HOSTS.has(url.hostname)
    );
  } catch {
    return false;
  }
}

function positiveProviderId(value: unknown): value is string {
  return (
    typeof value === "string" &&
    /^[1-9]\d{0,14}$/.test(value) &&
    Number.isSafeInteger(Number(value))
  );
}

function validateRecord(value: unknown, scope: ClinicFinancialSyncWorkerScope): ClaimedRecord {
  if (!value || typeof value !== "object" || Array.isArray(value))
    return fail("clinic_financial_sync_claim_invalid");
  const row = value as Record<string, unknown>;
  if (
    !UUID.test(String(row.syncId)) ||
    !UUID.test(String(row.id)) ||
    !UUID.test(String(row.clientId)) ||
    row.empresaId !== scope.empresaId ||
    row.productId !== scope.productId ||
    typeof row.financialVersion !== "string" ||
    !HASH.test(row.financialVersion) ||
    typeof row.version !== "string" ||
    !HASH.test(row.version) ||
    row.version !== row.financialVersion ||
    (row.status !== "CLAIMED" && row.status !== "UNKNOWN") ||
    !["PAGANTE", "ATRASADO", "CANCELADO"].includes(String(row.financialStatus)) ||
    !validCpf(row.cpf) ||
    typeof row.name !== "string" ||
    row.name.trim().length < 1 ||
    row.name.length > 180 ||
    (row.email !== undefined &&
      row.email !== null &&
      (typeof row.email !== "string" || row.email.length > 254)) ||
    (row.phone !== undefined &&
      row.phone !== null &&
      (typeof row.phone !== "string" || row.phone.length > 40)) ||
    !approvedOrigin(row.providerBaseUrl) ||
    !UUID.test(String(row.defaultAgentId)) ||
    row.allowCreate !== false ||
    !positiveProviderId(row.providerPatientId) ||
    (row.providerPlanId !== null && ![203, 204, 206].includes(Number(row.providerPlanId))) ||
    (row.providerPlanId !== null && !Number.isSafeInteger(row.providerPlanId)) ||
    (row.financialStatus === "PAGANTE" &&
      (row.providerPlanId === null || typeof row.coverageUntil !== "string")) ||
    (row.financialStatus !== "PAGANTE" &&
      (row.providerPlanId !== null || row.coverageUntil !== null)) ||
    (row.coverageUntil !== null &&
      row.coverageUntil !== undefined &&
      (typeof row.coverageUntil !== "string" ||
        !/^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d(?:\.\d{1,9})?(?:Z|[+-]\d\d:\d\d)$/.test(
          row.coverageUntil,
        ) ||
        !Number.isFinite(Date.parse(row.coverageUntil)))) ||
    (row.holderCpf !== undefined && row.holderCpf !== null && !validCpf(row.holderCpf)) ||
    (row.trialId !== undefined && row.trialId !== null && !UUID.test(String(row.trialId))) ||
    (row.lsxTag !== undefined &&
      row.lsxTag !== null &&
      (row.lsxTag !== "TRIAL" || row.financialStatus !== "PAGANTE"))
  )
    return fail("clinic_financial_sync_claim_invalid");
  return row as unknown as ClaimedRecord;
}

function claimedRows(value: unknown): unknown[] {
  const records =
    value && typeof value === "object" && !Array.isArray(value)
      ? (value as Record<string, unknown>).records
      : value;
  if (!Array.isArray(records) || records.length > MAX_BATCH)
    return fail("clinic_financial_sync_claim_invalid");
  return records;
}

function unwrapRpc(data: unknown, error: unknown, code: string): unknown {
  if (error) return fail(code);
  return data;
}

export async function processClinicFinancialSyncBatch(
  deps: ClinicFinancialSyncWorkerDeps,
  scope: ClinicFinancialSyncWorkerScope,
): Promise<ClinicFinancialSyncWorkerResult> {
  const limit = scope?.limit ?? MAX_BATCH;
  if (
    !scope ||
    !UUID.test(scope.empresaId) ||
    !UUID.test(scope.productId) ||
    !Number.isSafeInteger(limit) ||
    limit < 1 ||
    limit > MAX_BATCH ||
    !["provider_toggle", "manual_review"].includes(scope.suspension ?? "provider_toggle")
  )
    fail("clinic_financial_sync_scope_invalid");
  const suspension = scope.suspension ?? "provider_toggle";
  const claim = await deps.service.rpc("eva_clinic_financial_sync_claim_batch", {
    p_limit: limit,
    p_empresa_id: scope.empresaId,
    p_product_id: scope.productId,
  });
  const raw = claimedRows(unwrapRpc(claim.data, claim.error, "clinic_financial_sync_claim_failed"));
  if (raw.length > limit) fail("clinic_financial_sync_claim_invalid");
  // Validate the entire claim before resolving credentials or making any provider request.
  // One malformed row (invalid CPF, plan outside 203/204/206, ...) is isolated: it is logged
  // and set aside, and the other rows of the batch proceed. Only a structural problem of the
  // claim itself (not a list, over the limit, duplicated sync id) still fails the whole batch.
  const records: ClaimedRecord[] = [];
  const rejected: unknown[] = [];
  for (const item of raw) {
    try {
      records.push(validateRecord(item, scope));
    } catch {
      rejected.push(item);
    }
  }
  const seen = new Set<string>();
  for (const record of records) {
    if (seen.has(record.syncId)) fail("clinic_financial_sync_claim_invalid");
    seen.add(record.syncId);
  }

  const result: ClinicFinancialSyncWorkerResult = {
    claimed: records.length,
    verified: 0,
    unknown: 0,
    superseded: 0,
    invalid: 0,
    externalEffects: false,
    suspensionReviewsOpen: 0,
  };
  let reviewReportFailed = false;
  for (const item of rejected) {
    result.invalid!++;
    logFailure({
      fn: "asaas-payment-inbox-worker",
      event: "clinic_financial_sync_row_invalid",
      reason: "claim_row_invalid",
      message:
        "Uma linha do lote de sincronização com a LSX veio com dado inválido (CPF ou plano fora do esperado) e foi separada; as demais linhas seguiram. Corrija o cadastro do paciente e a linha volta na próxima rodada.",
    });
    // A row of this company and product with a usable id and version goes back to UNKNOWN so it
    // is retried later and shows up for review, instead of staying claimed until the lease ends.
    // A row of another scope is never touched.
    const row = item && typeof item === "object" ? (item as Record<string, unknown>) : null;
    if (
      row &&
      row.empresaId === scope.empresaId &&
      row.productId === scope.productId &&
      UUID.test(String(row.syncId)) &&
      typeof row.version === "string" &&
      HASH.test(row.version)
    ) {
      try {
        await deps.service.rpc("eva_clinic_financial_sync_complete", {
          p_sync_id: row.syncId,
          p_status: "UNKNOWN",
          p_patient_id: null,
          p_tag_id: null,
          p_receipt_hash: null,
          p_version: row.version,
        });
      } catch {
        // The lease expires and the row returns on its own; nothing else to do here.
      }
    }
  }
  const fetcher = deps.fetcher ?? fetch;
  for (const record of records) {
    // An UNKNOWN record is applied again, not only read. With allowCreate
    // false the worker never creates a patient; update-patient and
    // toggle-patient-status set an absolute state, so repeating them is safe.
    // Read-only reconciliation left a life stuck forever after one LSX
    // timeout or 5xx, and its later payments or overdues never reached LSX.
    // The database spaces the retries (next_attempt_at, 20261019230300).
    // Under manual-review suspension a person inactivates the patient, so an
    // UNKNOWN suspension there is only read until that person acts.
    const mode =
      record.status === "UNKNOWN" &&
      suspension === "manual_review" &&
      record.financialStatus !== "PAGANTE"
        ? "reconcile"
        : "provision";
    let providerPatientId: string | null = null;
    let tagId: string | null = null;
    let receiptHash: string | null = null;
    const trackedFetch: typeof fetch = async (input, init = {}) => {
      if ((init.method ?? "GET").toUpperCase() !== "GET") result.externalEffects = true;
      return fetcher(input, init);
    };
    let targetStatus: "VERIFIED" | "UNKNOWN" = "UNKNOWN";
    let review: ClinicSuspensionReview | null = null;
    try {
      const config = await deps.resolveConfig(record);
      if (
        !config ||
        typeof config.token !== "string" ||
        !config.token ||
        !approvedOrigin(config.base) ||
        new URL(config.base).origin !== new URL(record.providerBaseUrl).origin
      )
        fail("clinic_financial_sync_config_invalid");
      const receipt = await syncClinicFinancialPlan(
        trackedFetch,
        config,
        {
          clientId: record.clientId,
          cpf: record.cpf,
          name: record.name,
          ...(record.email ? { email: record.email } : {}),
          ...(record.phone ? { phone: record.phone } : {}),
          financialStatus: record.financialStatus,
          providerPlanId: record.providerPlanId,
          coverageUntil: record.coverageUntil,
          ...(record.holderCpf ? { holderCpf: record.holderCpf } : {}),
          providerPatientId: Number(record.providerPatientId),
          ...(record.trialId ? { trialId: record.trialId } : {}),
          ...(record.lsxTag === "TRIAL" && record.financialStatus === "PAGANTE"
            ? { lsxTag: "TRIAL" as const }
            : {}),
          version: record.version,
          allowCreate: false,
        },
        mode,
        { suspension },
      );
      providerPatientId = String(receipt.patientId);
      tagId = String(receipt.tagId);
      receiptHash = receipt.receiptHash;
      targetStatus = "VERIFIED";
    } catch (error) {
      // Represent config/provider failures as UNKNOWN without logging PII.
      // A status change LSX refused (403) or that awaits a person is also
      // UNKNOWN, but must reach C-Level instead of silently staying ACTIVE.
      const code = error instanceof Error ? error.message : "";
      // The record becomes UNKNOWN; the log keeps why (code only, no PII).
      logFailure({
        fn: "asaas-payment-inbox-worker",
        event: "clinic_financial_sync_unknown",
        reason: failureReason(error, "lsx_sync_failed"),
        context: { mode, financial_status: record.financialStatus },
      });
      if (code === CLINIC_STATUS_TOGGLE_FORBIDDEN || code === CLINIC_SUSPENSION_REVIEW_REQUIRED)
        review = {
          empresaId: record.empresaId,
          productId: record.productId,
          syncId: record.syncId,
          clientId: record.clientId,
          providerPatientId: record.providerPatientId,
          financialStatus: record.financialStatus,
          financialVersion: record.financialVersion,
          issueCode:
            code === CLINIC_SUSPENSION_REVIEW_REQUIRED
              ? "lsx_suspension_manual_review"
              : record.financialStatus === "PAGANTE"
                ? "lsx_reactivation_forbidden"
                : "lsx_suspension_forbidden",
          suspensionMode: suspension,
        };
    }
    if (review) {
      try {
        if (!deps.suspensionReviews) fail("clinic_suspension_review_surface_missing");
        await deps.suspensionReviews.open(review);
        result.suspensionReviewsOpen!++;
      } catch (error) {
        reviewReportFailed = true;
        logFailure({
          fn: "asaas-payment-inbox-worker",
          event: "clinic_suspension_review_open_failed",
          reason: failureReason(error, "review_open_failed"),
        });
      }
    }

    let completion: { data: unknown; error: unknown } | null = null;
    try {
      completion = await deps.service.rpc("eva_clinic_financial_sync_complete", {
        p_sync_id: record.syncId,
        p_status: targetStatus,
        p_patient_id: targetStatus === "VERIFIED" ? providerPatientId : null,
        p_tag_id: targetStatus === "VERIFIED" ? tagId : null,
        p_receipt_hash: targetStatus === "VERIFIED" ? receiptHash : null,
        p_version: record.version,
      });
    } catch {
      // Treat transport errors like RPC errors; the receipt cannot be reported as committed.
    }
    if (!completion || completion.error) {
      logFailure({
        fn: "asaas-payment-inbox-worker",
        event: "clinic_financial_sync_unknown",
        reason: completion
          ? prefixedReason("complete_error", completion.error)
          : "complete_transport",
        context: { target_status: targetStatus },
      });
      if (targetStatus === "VERIFIED") {
        // A receipt not atomically accepted is never reported as verified.
        try {
          await deps.service.rpc("eva_clinic_financial_sync_complete", {
            p_sync_id: record.syncId,
            p_status: "UNKNOWN",
            p_patient_id: null,
            p_tag_id: null,
            p_receipt_hash: null,
            p_version: record.version,
          });
        } catch {
          // Lease recovery will retry through the UNKNOWN flow if the store is unavailable.
        }
      }
      result.unknown++;
      continue;
    }
    const status =
      completion.data && typeof completion.data === "object"
        ? (completion.data as Record<string, unknown>).status
        : null;
    if (status === "SUPERSEDED") {
      result.superseded++;
    } else if (targetStatus === "VERIFIED" && status === "VERIFIED") {
      result.verified++;
    } else {
      result.unknown++;
      if (targetStatus === "VERIFIED")
        logFailure({
          fn: "asaas-payment-inbox-worker",
          event: "clinic_financial_sync_unknown",
          reason: `complete_status_${failureReason(status, "missing")}`,
        });
    }
    if (
      targetStatus === "VERIFIED" &&
      (status === "VERIFIED" || status === "SUPERSEDED") &&
      deps.suspensionReviews
    ) {
      // A person fixed it in LSX and the read-only reconcile proved it.
      try {
        await deps.suspensionReviews.resolve({
          empresaId: record.empresaId,
          syncId: record.syncId,
        });
      } catch {
        // An open item left behind stays visible; it is never a silent loss.
      }
    }
  }
  // Completions above are committed; failing now makes the scheduler run loud.
  if (reviewReportFailed) fail("clinic_suspension_review_report_failed");
  return result;
}
