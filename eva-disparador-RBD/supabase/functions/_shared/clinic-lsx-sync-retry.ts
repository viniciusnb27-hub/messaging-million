import type { ClinicFinancialSyncConfig } from "./clinic-financial-sync-config.ts";
import { failureReason, logFailure } from "./failure-log.ts";

/**
 * Trem Vendas MVP · G1 (20261120700000). After each run of the Asaas inbox
 * worker, every LSX sync row still pending (env off, bad config or LSX error)
 * becomes an idempotent pendência in eva_data_quality_issues, and past N
 * attempts or X minutes the Diretoria gets one WhatsApp alert. Database only:
 * it never calls LSX, so the 25-lives-per-run batch limit is untouched. The
 * retry itself stays the database backoff plus the next worker run.
 *
 * Behind the flag eva.lsx_sync_retentativa (OFF): the RPC answers ran=false
 * and this returns null, so the run receipt is exactly the one without it.
 * Never throws: a failure here never blocks the payment posting.
 */
export type ClinicLsxSyncRetryRpc = {
  rpc(name: string, args?: Record<string, unknown>): PromiseLike<{ data: unknown; error: unknown }>;
};

export type ClinicLsxSyncRetryReceipt = {
  ran: true;
  reason: string;
  pending: number;
  opened: number;
  resolved: number;
  alertDue: number;
  alertsQueued: number;
};

const REASON = /^[a-z0-9_]{2,80}$/;
const COUNTERS = ["pending", "opened", "resolved", "alertDue", "alertsQueued"] as const;

/** Why this run left LSX rows pending, as a short PII-free code. */
export function clinicLsxSyncPendingReason(
  config: ClinicFinancialSyncConfig,
  outcome?: { unknown?: number; failed?: boolean },
): string {
  if (!config.enabled) {
    if (config.error) return REASON.test(config.error) ? config.error : "config_error";
    return "clinic_financial_sync_env_off";
  }
  if (outcome?.failed) return "clinic_financial_sync_batch_failed";
  if ((outcome?.unknown ?? 0) > 0) return "lsx_sync_failed";
  return "lsx_sync_waiting";
}

let rpcFailureLogged = false;

/** Test hook: the "log once per isolate" guard. */
export function resetClinicLsxSyncRetryLogGuard() {
  rpcFailureLogged = false;
}

export async function runClinicLsxSyncRetryTick(
  service: (() => ClinicLsxSyncRetryRpc) | ClinicLsxSyncRetryRpc,
  scope: { empresaId: string; productId: string },
  reason: string,
): Promise<ClinicLsxSyncRetryReceipt | null> {
  try {
    const client = typeof service === "function" ? service() : service;
    const { data, error } = await client.rpc("eva_clinic_lsx_sync_pendencias_tick", {
      p_empresa_id: scope.empresaId,
      p_product_id: scope.productId,
      p_reason: REASON.test(reason) ? reason : "unknown",
    });
    if (error) throw new Error("lsx_sync_retry_rpc_failed");
    const body = data && typeof data === "object" ? (data as Record<string, unknown>) : null;
    if (!body || body.ran !== true) return null;
    const receipt = {
      ran: true,
      reason: typeof body.reason === "string" && REASON.test(body.reason) ? body.reason : "unknown",
    } as ClinicLsxSyncRetryReceipt;
    for (const key of COUNTERS) {
      const value = body[key];
      receipt[key] = Number.isSafeInteger(value) && (value as number) >= 0 ? (value as number) : 0;
    }
    return receipt;
  } catch (error) {
    if (!rpcFailureLogged) {
      rpcFailureLogged = true;
      logFailure({
        fn: "asaas-payment-inbox-worker",
        event: "clinic_lsx_sync_retry_failed",
        reason: failureReason(error, "lsx_sync_retry_failed"),
        message:
          "Não consegui registrar as pendências de liberação na LSX nesta rodada. Os pagamentos seguem normalmente e a próxima rodada tenta de novo.",
      });
    }
    return null;
  }
}
