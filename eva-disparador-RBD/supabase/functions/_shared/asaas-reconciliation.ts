import { asaasApiBaseUrl } from "./asaas-environment.ts";
import { normalizeAsaasPaymentEvent } from "./asaas-payment-event.ts";
import { MOBIMEDICAL_ASAAS_INBOX_SCOPE } from "./asaas-payment-inbox-worker.ts";
import type { FetchLike } from "./finance-sale-checkout.ts";

// Periodic Asaas x EVA reconciliation (migration 20261024270100). The webhook
// stays the fast path; this is the safety net for when it fails or Asaas
// pauses the account's webhook queue (15 failures in a row, 23/10/2026).
//
// Each bounded run, at most every EVA_ASAAS_RECONCILIATION_INTERVAL_MINUTES:
//   1. reads the payments RECEIVED in the last 48 h (GET /v3/payments) and the
//      webhook state (GET /v3/webhooks). Read-only: nothing is written to Asaas;
//   2. hands them to the database, which keeps the snapshot and, in "repair"
//      mode, puts the PAYMENT_RECEIVED of a payment with no inbox event after
//      the grace period into the same inbox the webhook uses;
//   3. finishes the run: daily report and, with EVA_ASAAS_RECONCILIATION_ALERTS,
//      alerts in eva_data_quality_issues.
// Off unless EVA_ASAAS_RECONCILIATION_MODE is "observe" or "repair".
//
// Migration 20261107100000: with eva.asaas_conciliacao_separa_saas the database
// skips gf-saas: references (GestorFlow SaaS invoices on this same account).
// With EVA_ASAAS_RECONCILIATION_CASH=true the run also reads RECEIVED_IN_CASH,
// which the webhook normalizer refuses: stored for the report and the nonpayment
// guard only. It never enters the inbox and never posts a payment.

export type AsaasReconciliationMode = "off" | "observe" | "repair";

export type AsaasReconciliationConfig = {
  mode: AsaasReconciliationMode;
  alerts: boolean;
  cash: boolean;
  intervalSeconds: number;
  graceSeconds: number;
};

export type AsaasWebhookState = "ok" | "interrupted" | "disabled" | "not_found" | "unavailable";

export type AsaasWebhookHealth = { state: AsaasWebhookState; webhooks?: number };

export type AsaasReconciliationService = {
  rpc(
    name: string,
    parameters: Record<string, unknown>,
  ): PromiseLike<{ data: unknown; error: unknown }>;
};

export type AsaasReconciliationDependencies = {
  service: AsaasReconciliationService;
  env: (name: string) => string | undefined;
  resolveConnection: (empresaId: string) => { empresaId: string; accountRef: string } | null;
  /** Asaas API key (edge secret or vault). Never logged or returned. */
  token: () => Promise<unknown>;
  fetcher?: FetchLike;
};

export type AsaasReconciliationReceipt = {
  enabled: boolean;
  ran: boolean;
  mode?: AsaasReconciliationMode;
  reason?: string;
  configError?: string;
  fetched?: number;
  present?: number;
  injected?: number;
  missing?: number;
  pendingGrace?: number;
  invalid?: number;
  saasSkipped?: number;
  cashSeen?: number;
  truncated?: boolean;
  webhook?: AsaasWebhookState;
  errorCode?: string;
  alertsOpened?: number;
  externalEffects: false;
};

export class AsaasReconciliationError extends Error {
  constructor(public readonly code: string) {
    super(`asaas_reconciliation_${code}`);
    this.name = "AsaasReconciliationError";
  }
}

const PAGE_SIZE = 100;
const MAX_PAGES = 50;
const INGEST_CHUNK = 200;
const MAX_RESPONSE_BYTES = 2_097_152;
const WEBHOOK_PATH = "/functions/v1/asaas-webhook";
/** Deterministic: one injection per payment, even if two runs overlap. */
export const RECONCILE_EVENT_PREFIX = "eva_reconcile_";
export const RECONCILE_CASH_EVENT_PREFIX = "eva_reconcile_cash_";

function integerMinutes(value: string | undefined, fallback: number, min: number, max: number) {
  if (value === undefined || value.trim() === "") return fallback;
  if (!/^\d{1,4}$/.test(value.trim())) throw new Error("asaas_reconciliation_config_invalid");
  const minutes = Number(value.trim());
  if (minutes < min || minutes > max) throw new Error("asaas_reconciliation_config_invalid");
  return minutes;
}

/** Fail-closed parse. Unset means off; any typo refuses to run. */
export function readAsaasReconciliationConfig(
  get: (name: string) => string | undefined,
): AsaasReconciliationConfig {
  const rawMode = get("EVA_ASAAS_RECONCILIATION_MODE")?.trim() ?? "";
  const mode: AsaasReconciliationMode | null =
    rawMode === "" || rawMode === "off"
      ? "off"
      : rawMode === "observe" || rawMode === "repair"
        ? rawMode
        : null;
  if (!mode) throw new Error("asaas_reconciliation_config_invalid");
  const rawAlerts = get("EVA_ASAAS_RECONCILIATION_ALERTS")?.trim() ?? "";
  if (!["", "true", "false"].includes(rawAlerts))
    throw new Error("asaas_reconciliation_config_invalid");
  const rawCash = get("EVA_ASAAS_RECONCILIATION_CASH")?.trim() ?? "";
  if (!["", "true", "false"].includes(rawCash))
    throw new Error("asaas_reconciliation_config_invalid");
  const intervalMinutes = integerMinutes(
    get("EVA_ASAAS_RECONCILIATION_INTERVAL_MINUTES"),
    15,
    5,
    360,
  );
  const graceMinutes = integerMinutes(get("EVA_ASAAS_RECONCILIATION_GRACE_MINUTES"), 10, 2, 120);
  return {
    mode,
    alerts: rawAlerts === "true",
    cash: rawCash === "true",
    intervalSeconds: intervalMinutes * 60,
    graceSeconds: graceMinutes * 60,
  };
}

async function readJson(response: Response): Promise<Record<string, unknown>> {
  const declared = Number(response.headers.get("content-length") ?? 0);
  if (Number.isFinite(declared) && declared > MAX_RESPONSE_BYTES)
    throw new AsaasReconciliationError("response_too_large");
  let text: string;
  try {
    text = await response.text();
  } catch {
    throw new AsaasReconciliationError("response_unavailable");
  }
  if (new TextEncoder().encode(text).byteLength > MAX_RESPONSE_BYTES)
    throw new AsaasReconciliationError("response_too_large");
  let value: unknown;
  try {
    value = JSON.parse(text);
  } catch {
    throw new AsaasReconciliationError("invalid_response");
  }
  if (!value || typeof value !== "object" || Array.isArray(value))
    throw new AsaasReconciliationError("invalid_response");
  return value as Record<string, unknown>;
}

async function asaasGet(
  fetcher: FetchLike,
  token: string,
  path: string,
  code: string,
): Promise<{ status: number; body: Record<string, unknown> | null }> {
  let response: Response;
  try {
    response = await fetcher(`${asaasApiBaseUrl()}${path}`, {
      method: "GET",
      redirect: "error",
      signal: AbortSignal.timeout(15_000),
      headers: { accept: "application/json", access_token: token },
    });
  } catch {
    throw new AsaasReconciliationError(`${code}_unavailable`);
  }
  if (!response.ok) return { status: response.status, body: null };
  return { status: response.status, body: await readJson(response) };
}

const DAY = /^\d{4}-\d{2}-\d{2}$/;

/** GET /v3/payments?status=<status> within [from, to] (paymentDate), paginated. */
export async function listReceivedAsaasPayments(
  fetcher: FetchLike,
  token: string,
  from: string,
  to: string,
  status: "RECEIVED" | "RECEIVED_IN_CASH" = "RECEIVED",
): Promise<{ payments: Record<string, unknown>[]; truncated: boolean }> {
  if (!DAY.test(from) || !DAY.test(to)) throw new AsaasReconciliationError("invalid_window");
  const payments: Record<string, unknown>[] = [];
  for (let page = 0; page < MAX_PAGES; page += 1) {
    const query = new URLSearchParams({
      status,
      "paymentDate[ge]": from,
      "paymentDate[le]": to,
      limit: String(PAGE_SIZE),
      offset: String(page * PAGE_SIZE),
    });
    const result = await asaasGet(fetcher, token, `/payments?${query}`, "payments");
    const body = result.body;
    if (!body) throw new AsaasReconciliationError(`payments_http_${result.status}`);
    if (!Array.isArray(body.data) || typeof body.hasMore !== "boolean")
      throw new AsaasReconciliationError("invalid_response");
    for (const item of body.data) {
      if (item && typeof item === "object" && !Array.isArray(item))
        payments.push(item as Record<string, unknown>);
    }
    if (!body.hasMore) return { payments, truncated: false };
  }
  return { payments, truncated: true };
}

function webhookStateOf(webhooks: Record<string, unknown>[]): AsaasWebhookHealth {
  const ours = webhooks.filter(
    (webhook) => typeof webhook.url === "string" && webhook.url.includes(WEBHOOK_PATH),
  );
  if (ours.length === 0) return { state: "not_found", webhooks: 0 };
  if (ours.some((webhook) => webhook.enabled === false))
    return { state: "disabled", webhooks: ours.length };
  if (ours.some((webhook) => webhook.interrupted === true))
    return { state: "interrupted", webhooks: ours.length };
  return { state: "ok", webhooks: ours.length };
}

/**
 * GET /v3/webhooks (falls back to the single legacy GET /v3/webhook). Asaas
 * marks a paused queue with interrupted=true. Never throws: an unreadable
 * state is "unavailable" and does not stop the payment reconciliation.
 */
export async function readAsaasWebhookHealth(
  fetcher: FetchLike,
  token: string,
): Promise<AsaasWebhookHealth> {
  try {
    const list = await asaasGet(fetcher, token, "/webhooks?limit=100", "webhooks");
    if (list.body) {
      if (!Array.isArray(list.body.data)) return { state: "unavailable" };
      return webhookStateOf(
        list.body.data.filter(
          (item): item is Record<string, unknown> =>
            Boolean(item) && typeof item === "object" && !Array.isArray(item),
        ),
      );
    }
    if (list.status !== 404) return { state: "unavailable" };
    const legacy = await asaasGet(fetcher, token, "/webhook", "webhooks");
    if (!legacy.body) return { state: legacy.status === 404 ? "not_found" : "unavailable" };
    return webhookStateOf([legacy.body]);
  } catch {
    return { state: "unavailable" };
  }
}

/** The PAYMENT_RECEIVED the webhook would have stored, via the same normalizer. */
export function reconciliationEvent(payment: Record<string, unknown>) {
  if (payment.deleted === true || payment.status !== "RECEIVED") return null;
  if (typeof payment.id !== "string" || payment.id.length > 241) return null;
  try {
    return normalizeAsaasPaymentEvent({
      id: `${RECONCILE_EVENT_PREFIX}${payment.id}`,
      event: "PAYMENT_RECEIVED",
      payment,
    });
  } catch {
    return null;
  }
}

/** A cash receipt for the report only; the database never puts it in the inbox. */
export function reconciliationCashEvent(payment: Record<string, unknown>) {
  if (payment.deleted === true || payment.status !== "RECEIVED_IN_CASH") return null;
  if (typeof payment.id !== "string" || payment.id.length > 236) return null;
  try {
    return normalizeAsaasPaymentEvent({
      id: `${RECONCILE_CASH_EVENT_PREFIX}${payment.id}`,
      event: "PAYMENT_RECEIVED_IN_CASH",
      payment,
    });
  } catch {
    return null;
  }
}

function record(value: unknown, code: string): Record<string, unknown> {
  if (!value || typeof value !== "object" || Array.isArray(value))
    throw new AsaasReconciliationError(code);
  return value as Record<string, unknown>;
}

function count(value: unknown, code: string): number {
  if (typeof value !== "number" || !Number.isSafeInteger(value) || value < 0)
    throw new AsaasReconciliationError(code);
  return value;
}

async function call(
  service: AsaasReconciliationService,
  name: string,
  parameters: Record<string, unknown>,
): Promise<Record<string, unknown>> {
  const { data, error } = await service.rpc(name, parameters);
  if (error)
    throw new AsaasReconciliationError(`${name.replace(/^eva_finance_asaas_/, "")}_failed`);
  const result = record(data, `${name.replace(/^eva_finance_asaas_/, "")}_invalid`);
  if (result.externalEffects !== false)
    throw new AsaasReconciliationError(`${name.replace(/^eva_finance_asaas_/, "")}_invalid`);
  return result;
}

function errorCode(error: unknown): string {
  return error instanceof AsaasReconciliationError && /^[a-z0-9_]{1,80}$/.test(error.code)
    ? error.code
    : "reconciliation_failed";
}

/** One bounded run for the MobiMedical singleton production connection. */
export async function runAsaasReconciliation(
  dependencies: AsaasReconciliationDependencies,
): Promise<AsaasReconciliationReceipt> {
  let config: AsaasReconciliationConfig;
  try {
    config = readAsaasReconciliationConfig(dependencies.env);
  } catch {
    return {
      enabled: false,
      ran: false,
      configError: "asaas_reconciliation_config_invalid",
      externalEffects: false,
    };
  }
  if (config.mode === "off")
    return { enabled: false, ran: false, reason: "disabled", externalEffects: false };

  const scope = MOBIMEDICAL_ASAAS_INBOX_SCOPE;
  let connection: { empresaId: string; accountRef: string } | null;
  try {
    connection = dependencies.resolveConnection(scope.empresaId);
  } catch {
    connection = null;
  }
  if (!connection || connection.empresaId !== scope.empresaId)
    return {
      enabled: true,
      ran: false,
      mode: config.mode,
      reason: "provider_unavailable",
      externalEffects: false,
    };

  const { service } = dependencies;
  const begun = await call(service, "eva_finance_asaas_reconciliation_begin", {
    p_empresa_id: scope.empresaId,
    p_account_ref: connection.accountRef,
    p_mode: config.mode,
    p_min_interval_seconds: config.intervalSeconds,
  });
  if (begun.started !== true)
    return {
      enabled: true,
      ran: false,
      mode: config.mode,
      reason: typeof begun.reason === "string" ? begun.reason : "not_started",
      externalEffects: false,
    };
  const runId = begun.runId;
  const from = begun.windowFrom;
  const to = begun.windowTo;
  if (typeof runId !== "string" || typeof from !== "string" || typeof to !== "string")
    throw new AsaasReconciliationError("begin_invalid");

  const receipt: AsaasReconciliationReceipt = {
    enabled: true,
    ran: true,
    mode: config.mode,
    fetched: 0,
    present: 0,
    injected: 0,
    missing: 0,
    pendingGrace: 0,
    invalid: 0,
    truncated: false,
    webhook: "unavailable",
    externalEffects: false,
  };
  let failure: string | null = null;
  let webhook: AsaasWebhookHealth = { state: "unavailable" };
  try {
    const rawToken = await dependencies.token();
    if (typeof rawToken !== "string" || !rawToken.trim())
      throw new AsaasReconciliationError("credential_unavailable");
    const token = rawToken.trim();
    const fetcher = dependencies.fetcher ?? fetch;
    webhook = await readAsaasWebhookHealth(fetcher, token);
    const { payments, truncated } = await listReceivedAsaasPayments(fetcher, token, from, to);
    receipt.truncated = truncated;
    receipt.fetched = payments.length;
    const ingest = async (
      items: Record<string, unknown>[],
      toEvent: (payment: Record<string, unknown>) => unknown,
    ) => {
      const events = [];
      for (const payment of items) {
        const event = toEvent(payment);
        if (event) events.push(event);
        else receipt.invalid = (receipt.invalid ?? 0) + 1;
      }
      for (let index = 0; index < events.length; index += INGEST_CHUNK) {
        const result = await call(service, "eva_finance_asaas_reconciliation_ingest", {
          p_run_id: runId,
          p_events: events.slice(index, index + INGEST_CHUNK),
          p_grace_seconds: config.graceSeconds,
        });
        // Absent until migration 20261107100000 is applied.
        const saasSkipped = count(result.saasSkipped ?? 0, "ingest_invalid");
        if (saasSkipped > 0) receipt.saasSkipped = (receipt.saasSkipped ?? 0) + saasSkipped;
        const cashSeen = count(result.cashSeen ?? 0, "ingest_invalid");
        if (cashSeen > 0) receipt.cashSeen = (receipt.cashSeen ?? 0) + cashSeen;
        receipt.present = (receipt.present ?? 0) + count(result.present, "ingest_invalid");
        receipt.injected = (receipt.injected ?? 0) + count(result.injected, "ingest_invalid");
        receipt.missing = (receipt.missing ?? 0) + count(result.missing, "ingest_invalid");
        receipt.pendingGrace =
          (receipt.pendingGrace ?? 0) + count(result.pendingGrace, "ingest_invalid");
        receipt.invalid = (receipt.invalid ?? 0) + count(result.invalid, "ingest_invalid");
        if (Array.isArray(result.paymentIds) && result.paymentIds.length > 0) {
          // Identifiers only: the operator's trail to the Asaas panel.
          console.error(
            JSON.stringify({
              event:
                config.mode === "repair"
                  ? "asaas_reconciliation_injected"
                  : "asaas_reconciliation_missing",
              paymentIds: result.paymentIds.filter(
                (id): id is string => typeof id === "string" && /^[A-Za-z0-9_-]{1,100}$/.test(id),
              ),
            }),
          );
        }
      }
    };
    await ingest(payments, reconciliationEvent);
    // After the RECEIVED ingest: a cash read failure never costs the money path.
    if (config.cash) {
      const cash = await listReceivedAsaasPayments(fetcher, token, from, to, "RECEIVED_IN_CASH");
      receipt.truncated = truncated || cash.truncated;
      receipt.fetched = payments.length + cash.payments.length;
      await ingest(cash.payments, reconciliationCashEvent);
    }
  } catch (error) {
    failure = errorCode(error);
  }
  receipt.webhook = webhook.state;
  if (webhook.state !== "ok" && webhook.state !== "unavailable") {
    console.error(JSON.stringify({ event: "asaas_webhook_unhealthy", state: webhook.state }));
  }

  const finished = await call(service, "eva_finance_asaas_reconciliation_finish", {
    p_run_id: runId,
    p_error_code: failure,
    p_truncated: receipt.truncated === true,
    p_webhook: webhook,
    p_alerts: config.alerts,
  });
  receipt.alertsOpened = count(finished.alertsOpened, "finish_invalid");
  if (failure) receipt.errorCode = failure;
  return receipt;
}
