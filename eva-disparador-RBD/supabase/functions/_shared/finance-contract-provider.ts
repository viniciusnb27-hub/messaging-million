import { asaasDefaultAccountToken } from "./asaas-runtime-token.ts";
import { asaasApiBaseUrl } from "./asaas-environment.ts";
import { MOBIMEDICAL_ASAAS_INBOX_SCOPE } from "./asaas-payment-inbox-worker.ts";
import { isCheckoutEffectsEnabled } from "./finance-sale-checkout-command.ts";
import {
  AsaasCheckoutError,
  isAsaasCheckoutExternalEffectPossible,
  issueAsaasSaleCheckout,
  reconcileAsaasSaleCheckout,
  type FetchLike,
} from "./finance-sale-checkout.ts";

// Provider steps of the contract rules (migration 20261019160000): cancel the
// Asaas subscription of a cancelled plan, issue one one-off PIX per pending
// fine or post-paid invoice, reconcile their receipts and issue post-paid
// invoices daily. Everything stays off behind the existing checkout effect
// permit and the singleton production connection. An unpaid fine gets up to
// three rounds: each missed due date moves the same PIX to a new due date
// (migration 20261023110500, behind eva.contract_fine_collection_retries);
// after the third the finance team takes over.

export type ContractProviderService = {
  rpc(
    name: string,
    parameters?: Record<string, unknown>,
  ): PromiseLike<{ data: unknown; error: unknown }>;
};

export const MOBIMEDICAL_CONTRACT_SCOPE = Object.freeze({
  ...MOBIMEDICAL_ASAAS_INBOX_SCOPE,
  productCode: "MOBIMEDICAL",
});

const MAX_RESPONSE_BYTES = 1_048_576;
const IDENTIFIER = /^[^\s\p{Cc}]{1,255}$/u;

/**
 * review: the provider answered something that contradicts Eva's record
 * (wrong customer or reference, subscription not found); a person decides.
 * Anything else is ambiguous and is reconciled by GET on the next run.
 */
export class AsaasSubscriptionCancelError extends Error {
  constructor(
    public readonly code: string,
    public readonly review = false,
  ) {
    super(`asaas_subscription_cancel_${code}`);
    this.name = "AsaasSubscriptionCancelError";
  }
}

function ambiguous(code: string): never {
  throw new AsaasSubscriptionCancelError(code);
}

function review(code: string): never {
  throw new AsaasSubscriptionCancelError(code, true);
}

async function readJson(response: Response): Promise<Record<string, unknown>> {
  const declared = Number(response.headers.get("content-length") ?? 0);
  if (Number.isFinite(declared) && declared > MAX_RESPONSE_BYTES) ambiguous("response_too_large");
  let text: string;
  try {
    text = await response.text();
  } catch {
    ambiguous("response_unavailable");
  }
  if (new TextEncoder().encode(text).byteLength > MAX_RESPONSE_BYTES)
    ambiguous("response_too_large");
  let value: unknown;
  try {
    value = JSON.parse(text);
  } catch {
    ambiguous("invalid_response");
  }
  if (!value || typeof value !== "object" || Array.isArray(value)) ambiguous("invalid_response");
  return value as Record<string, unknown>;
}

async function subscriptionRequest(
  fetcher: FetchLike,
  token: string,
  subscriptionId: string,
  method: "GET" | "DELETE",
): Promise<{ status: number; body: Record<string, unknown> | null }> {
  if (!IDENTIFIER.test(subscriptionId)) review("invalid_identifier");
  const url = `${asaasApiBaseUrl()}/subscriptions/${encodeURIComponent(subscriptionId)}`;
  let response: Response;
  try {
    response = await fetcher(url, {
      method,
      redirect: "error",
      signal: AbortSignal.timeout(15_000),
      headers: { accept: "application/json", access_token: token },
    });
  } catch {
    ambiguous("unavailable");
  }
  if (!response.ok) return { status: response.status, body: null };
  return { status: response.status, body: await readJson(response) };
}

/** DELETE /v3/subscriptions/{id}. Only an exact deleted receipt is success. */
export async function cancelAsaasSubscription(
  input: { token: string; subscriptionId: string },
  fetcher: FetchLike = fetch,
): Promise<"CANCELLED"> {
  const { status, body } = await subscriptionRequest(
    fetcher,
    input.token,
    input.subscriptionId,
    "DELETE",
  );
  if (!body) ambiguous(status === 404 ? "not_found" : status < 500 ? "rejected" : "unavailable");
  if (body.deleted !== true || body.id !== input.subscriptionId) ambiguous("receipt_mismatch");
  return "CANCELLED";
}

/**
 * GET /v3/subscriptions/{id}: CANCELLED when Asaas shows it deleted or no
 * longer active; ACTIVE (another DELETE is safe) only when it is still
 * active and still the one Eva created for this customer and reference.
 */
export async function readAsaasSubscriptionCancellation(
  input: {
    token: string;
    subscriptionId: string;
    providerCustomerId: string | null;
    externalReference: string;
  },
  fetcher: FetchLike = fetch,
): Promise<"CANCELLED" | "ACTIVE"> {
  const { status, body } = await subscriptionRequest(
    fetcher,
    input.token,
    input.subscriptionId,
    "GET",
  );
  if (!body) {
    if (status === 404) review("not_found");
    ambiguous(status < 500 ? "rejected" : "unavailable");
  }
  if (body.id !== input.subscriptionId) review("subscription_mismatch");
  if (input.providerCustomerId && body.customer !== input.providerCustomerId)
    review("customer_mismatch");
  if (body.externalReference != null && body.externalReference !== input.externalReference)
    review("reference_mismatch");
  if (body.deleted === true || body.status === "INACTIVE" || body.status === "EXPIRED")
    return "CANCELLED";
  if (body.status === "ACTIVE" && body.deleted !== true) return "ACTIVE";
  return ambiguous("status_unrecognized");
}

export type FineRescheduleTask = {
  taskId: string;
  leaseId: string;
  providerPaymentId: string;
  amountCents: number;
  dueDate: string;
  round: number;
};

/**
 * POST /v3/payments/{id} with only the new due date (the same PIX, link and
 * reference; Asaas notifies the customer again). Setting the same due date
 * twice is harmless, so a lost answer is simply retried.
 * Returns RESCHEDULED with the echoed receipt, RETRY, or MANUAL when Asaas
 * contradicts Eva's record.
 */
export async function rescheduleAsaasFinePayment(
  input: { token: string; paymentId: string; dueDate: string; amountCents: number },
  fetcher: FetchLike = fetch,
): Promise<
  | { outcome: "RESCHEDULED"; receipt: Record<string, unknown> }
  | { outcome: "RETRY" | "MANUAL"; code: string }
> {
  if (!IDENTIFIER.test(input.paymentId) || !/^\d{4}-\d{2}-\d{2}$/.test(input.dueDate))
    return { outcome: "MANUAL", code: "invalid_identifier" };
  const url = `${asaasApiBaseUrl()}/payments/${encodeURIComponent(input.paymentId)}`;
  let response: Response;
  try {
    response = await fetcher(url, {
      method: "POST",
      redirect: "error",
      signal: AbortSignal.timeout(15_000),
      headers: {
        accept: "application/json",
        "content-type": "application/json",
        access_token: input.token,
      },
      body: JSON.stringify({ dueDate: input.dueDate }),
    });
  } catch {
    return { outcome: "RETRY", code: "unavailable" };
  }
  if (response.status === 404) return { outcome: "MANUAL", code: "not_found" };
  if (!response.ok)
    return { outcome: "RETRY", code: response.status < 500 ? "rejected" : "unavailable" };
  let body: Record<string, unknown>;
  try {
    body = await readJson(response);
  } catch {
    return { outcome: "RETRY", code: "invalid_response" };
  }
  const valueCents = typeof body.value === "number" ? Math.round(body.value * 100) : NaN;
  if (body.id !== input.paymentId || valueCents !== input.amountCents || body.deleted === true)
    return { outcome: "MANUAL", code: "receipt_mismatch" };
  if (body.status !== "PENDING" && body.status !== "OVERDUE")
    return { outcome: "RETRY", code: "payment_not_open" };
  if (body.dueDate !== input.dueDate) return { outcome: "RETRY", code: "due_date_not_applied" };
  return {
    outcome: "RESCHEDULED",
    receipt: {
      paymentId: body.id,
      amountCents: valueCents,
      dueDate: body.dueDate,
      status: body.status,
    },
  };
}

export type SubscriptionValueTask = {
  taskId: string;
  leaseId: string;
  providerSubscriptionId: string;
  providerCustomerId: string | null;
  externalReference: string;
  amountCents: number;
};

/**
 * Upgrade com valor proporcional (migration 20261024270500): depois que o PIX
 * proporcional é pago, a assinatura passa a cobrar o mensal novo.
 * POST /v3/subscriptions/{id} com o valor e updatePendingPayments (as
 * cobranças já geradas e pendentes, todas de ciclos futuros, passam ao valor
 * novo). Gravar o mesmo valor duas vezes não muda nada: uma resposta perdida
 * é simplesmente repetida. MANUAL quando o Asaas contradiz o registro da Eva.
 */
export async function updateAsaasSubscriptionValue(
  input: {
    token: string;
    subscriptionId: string;
    providerCustomerId: string | null;
    externalReference: string;
    amountCents: number;
  },
  fetcher: FetchLike = fetch,
): Promise<
  | { outcome: "UPDATED"; receipt: Record<string, unknown> }
  | { outcome: "RETRY" | "MANUAL"; code: string }
> {
  if (
    !IDENTIFIER.test(input.subscriptionId) ||
    !Number.isSafeInteger(input.amountCents) ||
    input.amountCents <= 0
  )
    return { outcome: "MANUAL", code: "invalid_identifier" };
  const url = `${asaasApiBaseUrl()}/subscriptions/${encodeURIComponent(input.subscriptionId)}`;
  let response: Response;
  try {
    response = await fetcher(url, {
      method: "POST",
      redirect: "error",
      signal: AbortSignal.timeout(15_000),
      headers: {
        accept: "application/json",
        "content-type": "application/json",
        access_token: input.token,
      },
      body: JSON.stringify({ value: input.amountCents / 100, updatePendingPayments: true }),
    });
  } catch {
    return { outcome: "RETRY", code: "unavailable" };
  }
  if (response.status === 404) return { outcome: "MANUAL", code: "not_found" };
  if (!response.ok)
    return { outcome: "RETRY", code: response.status < 500 ? "rejected" : "unavailable" };
  let body: Record<string, unknown>;
  try {
    body = await readJson(response);
  } catch {
    return { outcome: "RETRY", code: "invalid_response" };
  }
  const valueCents = typeof body.value === "number" ? Math.round(body.value * 100) : NaN;
  if (
    body.id !== input.subscriptionId ||
    body.deleted === true ||
    (input.providerCustomerId && body.customer !== input.providerCustomerId) ||
    (body.externalReference != null && body.externalReference !== input.externalReference)
  )
    return { outcome: "MANUAL", code: "receipt_mismatch" };
  if (body.status !== "ACTIVE") return { outcome: "MANUAL", code: "subscription_not_active" };
  if (valueCents !== input.amountCents) return { outcome: "RETRY", code: "value_not_applied" };
  return {
    outcome: "UPDATED",
    receipt: { subscriptionId: body.id, amountCents: valueCents, status: body.status },
  };
}

export type AnnualMoveTask = SubscriptionValueTask & {
  nextDueDate: string;
  clearFrom: string;
  clearBefore: string;
};

const PAID_STATUSES = new Set(["RECEIVED", "CONFIRMED", "RECEIVED_IN_CASH", "DUNNING_RECEIVED"]);

async function asaasCall(
  fetcher: FetchLike,
  token: string,
  path: string,
  method: "GET" | "POST" | "DELETE",
  body?: Record<string, unknown>,
): Promise<{ status: number; body: Record<string, unknown> | null } | null> {
  let response: Response;
  try {
    response = await fetcher(`${asaasApiBaseUrl()}${path}`, {
      method,
      redirect: "error",
      signal: AbortSignal.timeout(15_000),
      headers: {
        accept: "application/json",
        ...(body ? { "content-type": "application/json" } : {}),
        access_token: token,
      },
      ...(body ? { body: JSON.stringify(body) } : {}),
    });
  } catch {
    return null;
  }
  if (!response.ok) return { status: response.status, body: null };
  try {
    return { status: response.status, body: await readJson(response) };
  } catch {
    return null;
  }
}

/**
 * Plano anual pago sobre uma assinatura mensal (migration 20261024270600):
 * o próximo vencimento vai para o fim do ano pago, com o mensal do plano
 * escolhido, e as cobranças pendentes que caíam dentro do ano são apagadas.
 * Repetir é seguro (mesma data, mesmo valor; as já apagadas somem da lista).
 * Uma cobrança paga dentro do ano é cobrança dupla: a pessoa decide (MANUAL).
 */
export async function moveAsaasSubscriptionForAnnual(
  input: {
    token: string;
    subscriptionId: string;
    providerCustomerId: string | null;
    externalReference: string;
    amountCents: number;
    nextDueDate: string;
    clearFrom: string;
    clearBefore: string;
  },
  fetcher: FetchLike = fetch,
): Promise<
  | { outcome: "UPDATED"; receipt: Record<string, unknown> }
  | { outcome: "RETRY" | "MANUAL"; code: string }
> {
  const day = /^\d{4}-\d{2}-\d{2}$/;
  if (
    !IDENTIFIER.test(input.subscriptionId) ||
    !Number.isSafeInteger(input.amountCents) ||
    input.amountCents <= 0 ||
    ![input.nextDueDate, input.clearFrom, input.clearBefore].every((value) => day.test(value))
  )
    return { outcome: "MANUAL", code: "invalid_identifier" };
  const subscriptionPath = `/subscriptions/${encodeURIComponent(input.subscriptionId)}`;
  const updated = await asaasCall(fetcher, input.token, subscriptionPath, "POST", {
    value: input.amountCents / 100,
    nextDueDate: input.nextDueDate,
    updatePendingPayments: false,
  });
  if (!updated) return { outcome: "RETRY", code: "unavailable" };
  if (updated.status === 404) return { outcome: "MANUAL", code: "not_found" };
  if (!updated.body)
    return { outcome: "RETRY", code: updated.status < 500 ? "rejected" : "unavailable" };
  const subscription = updated.body;
  if (
    subscription.id !== input.subscriptionId ||
    subscription.deleted === true ||
    (input.providerCustomerId && subscription.customer !== input.providerCustomerId) ||
    (subscription.externalReference != null &&
      subscription.externalReference !== input.externalReference)
  )
    return { outcome: "MANUAL", code: "receipt_mismatch" };
  if (subscription.status !== "ACTIVE")
    return { outcome: "MANUAL", code: "subscription_not_active" };
  const valueCents =
    typeof subscription.value === "number" ? Math.round(subscription.value * 100) : NaN;
  if (valueCents !== input.amountCents || subscription.nextDueDate !== input.nextDueDate)
    return { outcome: "RETRY", code: "subscription_not_moved" };
  const listed = await asaasCall(
    fetcher,
    input.token,
    `${subscriptionPath}/payments?limit=100&offset=0`,
    "GET",
  );
  if (!listed?.body) return { outcome: "RETRY", code: "payments_unavailable" };
  if (!Array.isArray(listed.body.data) || listed.body.hasMore === true)
    return { outcome: "MANUAL", code: "ambiguous_lookup" };
  const deleted: string[] = [];
  for (const item of listed.body.data) {
    if (!item || typeof item !== "object") return { outcome: "MANUAL", code: "invalid_response" };
    const payment = item as Record<string, unknown>;
    const dueDate = String(payment.dueDate ?? "");
    if (payment.deleted === true || dueDate < input.clearFrom || dueDate >= input.clearBefore)
      continue;
    if (typeof payment.id !== "string" || !IDENTIFIER.test(payment.id))
      return { outcome: "MANUAL", code: "invalid_identifier" };
    if (payment.subscription != null && payment.subscription !== input.subscriptionId)
      return { outcome: "MANUAL", code: "payment_mismatch" };
    const status = String(payment.status ?? "");
    if (PAID_STATUSES.has(status)) return { outcome: "MANUAL", code: "paid_charge_inside_block" };
    if (status !== "PENDING" && status !== "OVERDUE")
      return { outcome: "MANUAL", code: "charge_status_unrecognized" };
    const removed = await asaasCall(
      fetcher,
      input.token,
      `/payments/${encodeURIComponent(payment.id)}`,
      "DELETE",
    );
    if (!removed) return { outcome: "RETRY", code: "delete_unavailable" };
    if (removed.status === 404) continue;
    if (!removed.body || removed.body.deleted !== true || removed.body.id !== payment.id)
      return { outcome: "RETRY", code: "delete_not_confirmed" };
    deleted.push(payment.id);
  }
  return {
    outcome: "UPDATED",
    receipt: {
      subscriptionId: subscription.id,
      amountCents: valueCents,
      nextDueDate: subscription.nextDueDate,
      deletedPaymentIds: deleted,
    },
  };
}

export type ContractCancelTask = {
  taskId: string;
  leaseId: string;
  mode: "DISPATCH" | "RECONCILE";
  providerSubscriptionId: string;
  providerCustomerId: string | null;
  externalReference: string;
};

export type ContractChargeTask = {
  taskId: string;
  leaseId: string;
  mode: "DISPATCH" | "RECONCILE";
  // PLAN_UPGRADE: the prorated PIX of an upgrade (migration 20261024270500);
  // PLAN_ANNUAL: the single PIX of the annual plan (migration 20261024270600);
  // CLINIC_CONSULTATION: the PIX of a paid specialist consultation (20261027200000).
  kind:
    | "CONTRACT_FINE"
    | "POSTPAID_INVOICE"
    | "PLAN_UPGRADE"
    | "PLAN_ANNUAL"
    | "CLINIC_CONSULTATION";
  installmentId: string;
  externalReference: string;
  amountCents: number;
  dueDate: string;
  customer: { legalName: string; document: string; phone: string };
};

type Counts = { done: number; unknown: number; retry: number; review: number; failed: number };

export type ContractProviderReceipt = {
  enabled: boolean;
  reason?: "checkout_effects_disabled" | "provider_unavailable" | "billing_account_required";
  receivables: { claimed: number; processed: number; held: number } | null;
  postpaidIssue: { ran: boolean; issued: number } | null;
  cancels: Counts;
  charges: Counts;
  fineCollection: {
    handedToFinance: number;
    rescheduled: number;
    retry: number;
    manual: number;
    failed: number;
  };
  planUpgrades: { expired: number; updated: number; retry: number; manual: number; failed: number };
  planAnnuals: { expired: number; updated: number; retry: number; manual: number; failed: number };
  externalEffects: boolean;
};

export type ContractProviderDependencies = {
  service: ContractProviderService;
  env: Record<string, string | undefined>;
  resolveConnection(empresaId: string): { empresaId: string; accountRef: string } | null;
  fetcher?: FetchLike;
};

const zero = (): Counts => ({ done: 0, unknown: 0, retry: 0, review: 0, failed: 0 });

function record(value: unknown, code: string): Record<string, unknown> {
  if (!value || typeof value !== "object" || Array.isArray(value)) throw new Error(code);
  return value as Record<string, unknown>;
}

function count(value: unknown, code: string): number {
  if (typeof value !== "number" || !Number.isSafeInteger(value) || value < 0) throw new Error(code);
  return value;
}

async function call(service: ContractProviderService, name: string, parameters = {}) {
  const { data, error } = await service.rpc(name, parameters);
  if (error) throw new Error(`${name}_unavailable`);
  return data;
}

function cancelTasks(value: unknown): ContractCancelTask[] {
  if (!Array.isArray(value)) throw new Error("contract_provider_claim_invalid");
  return value.map((item) => {
    const task = record(item, "contract_provider_claim_invalid");
    if (
      typeof task.taskId !== "string" ||
      typeof task.leaseId !== "string" ||
      (task.mode !== "DISPATCH" && task.mode !== "RECONCILE") ||
      typeof task.providerSubscriptionId !== "string" ||
      typeof task.externalReference !== "string" ||
      (task.providerCustomerId != null && typeof task.providerCustomerId !== "string")
    )
      throw new Error("contract_provider_claim_invalid");
    return {
      taskId: task.taskId,
      leaseId: task.leaseId,
      mode: task.mode,
      providerSubscriptionId: task.providerSubscriptionId,
      providerCustomerId: (task.providerCustomerId as string | null) ?? null,
      externalReference: task.externalReference,
    };
  });
}

function chargeTasks(value: unknown): ContractChargeTask[] {
  if (!Array.isArray(value)) throw new Error("contract_provider_claim_invalid");
  return value.map((item) => {
    const task = record(item, "contract_provider_claim_invalid");
    const customer = record(task.customer, "contract_provider_claim_invalid");
    if (
      typeof task.taskId !== "string" ||
      typeof task.leaseId !== "string" ||
      (task.mode !== "DISPATCH" && task.mode !== "RECONCILE") ||
      (task.kind !== "CONTRACT_FINE" &&
        task.kind !== "POSTPAID_INVOICE" &&
        task.kind !== "PLAN_UPGRADE" &&
        task.kind !== "PLAN_ANNUAL" &&
        task.kind !== "CLINIC_CONSULTATION") ||
      typeof task.installmentId !== "string" ||
      typeof task.externalReference !== "string" ||
      typeof task.amountCents !== "number" ||
      !Number.isSafeInteger(task.amountCents) ||
      task.amountCents <= 0 ||
      typeof task.dueDate !== "string" ||
      typeof customer.legalName !== "string" ||
      typeof customer.document !== "string" ||
      typeof customer.phone !== "string"
    )
      throw new Error("contract_provider_claim_invalid");
    return {
      taskId: task.taskId,
      leaseId: task.leaseId,
      mode: task.mode,
      kind: task.kind,
      installmentId: task.installmentId,
      externalReference: task.externalReference,
      amountCents: task.amountCents,
      dueDate: task.dueDate,
      customer: {
        legalName: customer.legalName,
        document: customer.document,
        phone: customer.phone,
      },
    };
  });
}

function subscriptionValueTasks(value: unknown): SubscriptionValueTask[] {
  if (!Array.isArray(value)) throw new Error("plan_upgrade_claim_invalid");
  return value.map((item) => {
    const task = record(item, "plan_upgrade_claim_invalid");
    if (
      typeof task.taskId !== "string" ||
      typeof task.leaseId !== "string" ||
      typeof task.providerSubscriptionId !== "string" ||
      typeof task.externalReference !== "string" ||
      (task.providerCustomerId != null && typeof task.providerCustomerId !== "string") ||
      typeof task.amountCents !== "number" ||
      !Number.isSafeInteger(task.amountCents) ||
      task.amountCents <= 0
    )
      throw new Error("plan_upgrade_claim_invalid");
    return {
      taskId: task.taskId,
      leaseId: task.leaseId,
      providerSubscriptionId: task.providerSubscriptionId,
      providerCustomerId: (task.providerCustomerId as string | null) ?? null,
      externalReference: task.externalReference,
      amountCents: task.amountCents,
    };
  });
}

function annualMoveTasks(value: unknown): AnnualMoveTask[] {
  const day = /^\d{4}-\d{2}-\d{2}$/;
  return subscriptionValueTasks(value).map((task, index) => {
    const raw = record((value as unknown[])[index], "plan_annual_claim_invalid");
    if (
      typeof raw.nextDueDate !== "string" ||
      typeof raw.clearFrom !== "string" ||
      typeof raw.clearBefore !== "string" ||
      !day.test(raw.nextDueDate) ||
      !day.test(raw.clearFrom) ||
      !day.test(raw.clearBefore)
    )
      throw new Error("plan_annual_claim_invalid");
    return {
      ...task,
      nextDueDate: raw.nextDueDate,
      clearFrom: raw.clearFrom,
      clearBefore: raw.clearBefore,
    };
  });
}

function rescheduleTasks(value: unknown): FineRescheduleTask[] {
  if (!Array.isArray(value)) throw new Error("contract_fine_collection_claim_invalid");
  return value.map((item) => {
    const task = record(item, "contract_fine_collection_claim_invalid");
    if (
      typeof task.taskId !== "string" ||
      typeof task.leaseId !== "string" ||
      typeof task.providerPaymentId !== "string" ||
      typeof task.amountCents !== "number" ||
      !Number.isSafeInteger(task.amountCents) ||
      task.amountCents <= 0 ||
      typeof task.dueDate !== "string" ||
      typeof task.round !== "number"
    )
      throw new Error("contract_fine_collection_claim_invalid");
    return {
      taskId: task.taskId,
      leaseId: task.leaseId,
      providerPaymentId: task.providerPaymentId,
      amountCents: task.amountCents,
      dueDate: task.dueDate,
      round: task.round,
    };
  });
}

function errorCode(error: unknown): string {
  const message = error instanceof Error ? error.message : "";
  const code = message
    .replace(/^asaas_(checkout|subscription_cancel)_/, "")
    .toLowerCase()
    .replace(/[^a-z0-9_]/g, "_")
    .slice(0, 80);
  return /^[a-z0-9_]{1,80}$/.test(code) ? code : "provider_error";
}

// A pre-POST read that returned someone else's payment or customer is an
// integrity problem, not a transient failure.
const CHARGE_REVIEW_CODES = new Set([
  "customer_mismatch",
  "receipt_mismatch",
  "payment_not_issuable",
  "ambiguous_lookup",
  "checkout_url_invalid",
  "invalid_amount",
  "invalid_identifier",
]);

async function runCancel(
  task: ContractCancelTask,
  token: string,
  service: ContractProviderService,
  fetcher: FetchLike,
  counts: Counts,
): Promise<boolean> {
  let outcome: "CANCELLED" | "UNKNOWN" | "PENDING" | "REVIEW";
  let code: string | null = null;
  const dispatched = task.mode === "DISPATCH";
  try {
    if (dispatched) {
      outcome = await cancelAsaasSubscription(
        { token, subscriptionId: task.providerSubscriptionId },
        fetcher,
      );
    } else {
      const state = await readAsaasSubscriptionCancellation(
        {
          token,
          subscriptionId: task.providerSubscriptionId,
          providerCustomerId: task.providerCustomerId,
          externalReference: task.externalReference,
        },
        fetcher,
      );
      outcome = state === "CANCELLED" ? "CANCELLED" : "PENDING";
    }
  } catch (error) {
    code = errorCode(error);
    outcome =
      error instanceof AsaasSubscriptionCancelError && error.review && !dispatched
        ? "REVIEW"
        : "UNKNOWN";
  }
  try {
    await call(service, "eva_finance_contract_provider_cancel_finish", {
      p_task_id: task.taskId,
      p_lease_id: task.leaseId,
      p_outcome: outcome,
      p_error_code: code,
    });
    counts[
      outcome === "CANCELLED"
        ? "done"
        : outcome === "PENDING"
          ? "retry"
          : outcome === "REVIEW"
            ? "review"
            : "unknown"
    ] += 1;
  } catch {
    // The lease expires and the next run reconciles by GET.
    counts.failed += 1;
  }
  return dispatched;
}

async function runCharge(
  task: ContractChargeTask,
  token: string,
  service: ContractProviderService,
  fetcher: FetchLike,
  counts: Counts,
  created?: { value: ContractChargeCreated | null },
): Promise<boolean> {
  const input = {
    token,
    externalReference: task.externalReference,
    amountCents: task.amountCents,
    dueDate: task.dueDate,
    customer: task.customer,
  };
  let outcome: "CREATED" | "UNKNOWN" | "PENDING" | "REVIEW";
  let receipt: Record<string, unknown> | null = null;
  let code: string | null = null;
  let externalEffect = false;
  try {
    const issued =
      task.mode === "DISPATCH"
        ? await issueAsaasSaleCheckout(input, fetcher)
        : await reconcileAsaasSaleCheckout(input, fetcher);
    if (issued) {
      outcome = "CREATED";
      receipt = {
        customerId: issued.customerId,
        paymentId: issued.paymentId,
        paymentUrl: issued.checkoutUrl,
        amountCents: issued.amountCents,
        dueDate: task.dueDate,
        externalReference: issued.externalReference,
      };
    } else {
      // Absence after an ambiguous POST is never turned into another POST.
      outcome = "UNKNOWN";
      code = "reconcile_absent";
    }
    externalEffect = task.mode === "DISPATCH";
  } catch (error) {
    code = errorCode(error);
    externalEffect = isAsaasCheckoutExternalEffectPossible(error);
    if (externalEffect || task.mode === "RECONCILE")
      outcome = task.mode === "RECONCILE" && CHARGE_REVIEW_CODES.has(code) ? "REVIEW" : "UNKNOWN";
    else if (error instanceof AsaasCheckoutError && CHARGE_REVIEW_CODES.has(code))
      outcome = "REVIEW";
    else outcome = "PENDING";
  }
  try {
    await call(service, "eva_finance_contract_provider_charge_finish", {
      p_task_id: task.taskId,
      p_lease_id: task.leaseId,
      p_outcome: outcome,
      p_receipt: receipt,
      p_error_code: code,
    });
    counts[
      outcome === "CREATED"
        ? "done"
        : outcome === "PENDING"
          ? "retry"
          : outcome === "REVIEW"
            ? "review"
            : "unknown"
    ] += 1;
    // Only after the database accepted the receipt: this is what it stored.
    if (created && outcome === "CREATED" && receipt)
      created.value = {
        paymentId: String(receipt.paymentId),
        paymentUrl: String(receipt.paymentUrl),
      };
  } catch {
    counts.failed += 1;
  }
  return externalEffect;
}

/** The charge the database stored from a finished task (same values as the receipt). */
export type ContractChargeCreated = { paymentId: string; paymentUrl: string };

/**
 * One leased charge task outside the worker run: the checkout Edge issues the
 * prorated PIX of an upgrade right away (eva_patient_plan_upgrade_charge_claim
 * hands out the same task shape). Same POST-once / GET-to-reconcile rules.
 */
export async function runContractChargeTask(
  value: unknown,
  token: string,
  service: ContractProviderService,
  fetcher: FetchLike = fetch,
): Promise<{ externalEffect: boolean; counts: Counts; created: ContractChargeCreated | null }> {
  const [task] = chargeTasks([value]);
  const counts = zero();
  const created: { value: ContractChargeCreated | null } = { value: null };
  const externalEffect = await runCharge(task, token, service, fetcher, counts, created);
  return { externalEffect, counts, created: created.value };
}

/** One bounded run, called by the Asaas inbox worker after canonical posting. */
export async function runContractProviderSteps(
  dependencies: ContractProviderDependencies,
): Promise<ContractProviderReceipt> {
  const scope = MOBIMEDICAL_CONTRACT_SCOPE;
  const receipt: ContractProviderReceipt = {
    enabled: false,
    receivables: null,
    postpaidIssue: null,
    cancels: zero(),
    charges: zero(),
    fineCollection: { handedToFinance: 0, rescheduled: 0, retry: 0, manual: 0, failed: 0 },
    planUpgrades: { expired: 0, updated: 0, retry: 0, manual: 0, failed: 0 },
    planAnnuals: { expired: 0, updated: 0, retry: 0, manual: 0, failed: 0 },
    externalEffects: false,
  };
  const { service } = dependencies;
  // Issuing the month's post-paid invoices is a database step with no provider
  // effect, so it runs even while the Asaas permit is off. Before, it waited
  // for the permit, and the lives of a company Eva never invoiced were cut.
  const issued = record(
    await call(service, "eva_finance_postpaid_invoices_issue_daily"),
    "postpaid_issue_receipt_invalid",
  );
  if (typeof issued.ran !== "boolean" || issued.externalEffects !== false)
    throw new Error("postpaid_issue_receipt_invalid");
  receipt.postpaidIssue = {
    ran: issued.ran,
    issued: count(issued.issued, "postpaid_issue_receipt_invalid"),
  };
  let connection: { empresaId: string; accountRef: string } | null;
  try {
    connection = dependencies.resolveConnection(scope.empresaId);
  } catch {
    connection = null;
  }
  if (!connection || connection.empresaId !== scope.empresaId)
    return {
      ...receipt,
      reason: isCheckoutEffectsEnabled(dependencies.env, scope.empresaId, scope.productCode)
        ? "provider_unavailable"
        : "checkout_effects_disabled",
    };

  // Posting a fine / post-paid / upgrade / annual PIX that was already paid is
  // a database step too: it runs with the permit off, or the company that paid
  // keeps an open invoice and loses its lives at the due date.
  const received = record(
    await call(service, "eva_finance_contract_receivables_inbox_process", {
      p_empresa_id: scope.empresaId,
      p_account_ref: connection.accountRef,
      p_limit: 25,
    }),
    "contract_receivables_receipt_invalid",
  );
  if (received.externalEffects !== false) throw new Error("contract_receivables_receipt_invalid");
  receipt.receivables = {
    claimed: count(received.claimed, "contract_receivables_receipt_invalid"),
    processed: count(received.processed, "contract_receivables_receipt_invalid"),
    held: count(received.held, "contract_receivables_receipt_invalid"),
  };
  if (!isCheckoutEffectsEnabled(dependencies.env, scope.empresaId, scope.productCode))
    return { ...receipt, reason: "checkout_effects_disabled" };

  // The token comes before any lease: a missing secret claims nothing. The
  // default Asaas account belongs to MobiMedical only (same gate as checkout):
  // a company without that permission never charges through it.
  const {
    data: token,
    error: tokenError,
    refused,
  } = await asaasDefaultAccountToken(service, scope.empresaId);
  if (refused) return { ...receipt, reason: "billing_account_required" };
  if (tokenError || typeof token !== "string" || !token.trim())
    throw new Error("asaas_runtime_secret_unavailable");
  receipt.enabled = true;
  const fetcher = dependencies.fetcher ?? fetch;

  // Upgrades first: an upgrade whose cycle ended expires (its installment is
  // cancelled) before the charge claim below could still issue its PIX.
  const upgrades = record(
    await call(service, "eva_patient_plan_upgrade_provider_claim", {
      p_empresa_id: scope.empresaId,
      p_product_id: scope.productId,
      p_account_ref: connection.accountRef,
      p_limit: 10,
    }),
    "plan_upgrade_claim_invalid",
  );
  if (upgrades.externalEffects !== false) throw new Error("plan_upgrade_claim_invalid");
  receipt.planUpgrades.expired = count(upgrades.expired, "plan_upgrade_claim_invalid");
  const valueTasks = subscriptionValueTasks(upgrades.subscriptions);
  const annuals = record(
    await call(service, "eva_patient_plan_annual_provider_claim", {
      p_empresa_id: scope.empresaId,
      p_product_id: scope.productId,
      p_account_ref: connection.accountRef,
      p_limit: 10,
    }),
    "plan_annual_claim_invalid",
  );
  if (annuals.externalEffects !== false) throw new Error("plan_annual_claim_invalid");
  receipt.planAnnuals.expired = count(annuals.expired, "plan_annual_claim_invalid");
  const annualTasks = annualMoveTasks(annuals.subscriptions);

  const claimed = record(
    await call(service, "eva_finance_contract_provider_claim", {
      p_empresa_id: scope.empresaId,
      p_product_id: scope.productId,
      p_account_ref: connection.accountRef,
      p_limit: 10,
    }),
    "contract_provider_claim_invalid",
  );
  const cancels = cancelTasks(claimed.cancels);
  const charges = chargeTasks(claimed.charges);
  for (const task of cancels) {
    if (await runCancel(task, token.trim(), service, fetcher, receipt.cancels))
      receipt.externalEffects = true;
  }
  for (const task of charges) {
    if (await runCharge(task, token.trim(), service, fetcher, receipt.charges))
      receipt.externalEffects = true;
  }

  // Paid upgrades: the subscription charges the new monthly from the next cycle.
  for (const task of valueTasks) {
    const result = await updateAsaasSubscriptionValue(
      {
        token: token.trim(),
        subscriptionId: task.providerSubscriptionId,
        providerCustomerId: task.providerCustomerId,
        externalReference: task.externalReference,
        amountCents: task.amountCents,
      },
      fetcher,
    );
    receipt.externalEffects = true;
    try {
      await call(service, "eva_patient_plan_upgrade_provider_finish", {
        p_task_id: task.taskId,
        p_lease_id: task.leaseId,
        p_outcome: result.outcome,
        p_receipt: result.outcome === "UPDATED" ? result.receipt : null,
        p_error_code: result.outcome === "UPDATED" ? null : result.code,
      });
      receipt.planUpgrades[
        result.outcome === "UPDATED" ? "updated" : result.outcome === "RETRY" ? "retry" : "manual"
      ] += 1;
    } catch {
      // The lease expires and the next run sends the same value again.
      receipt.planUpgrades.failed += 1;
    }
  }

  // Paid annual renewals: the subscription waits for the end of the paid year.
  for (const task of annualTasks) {
    const result = await moveAsaasSubscriptionForAnnual(
      {
        token: token.trim(),
        subscriptionId: task.providerSubscriptionId,
        providerCustomerId: task.providerCustomerId,
        externalReference: task.externalReference,
        amountCents: task.amountCents,
        nextDueDate: task.nextDueDate,
        clearFrom: task.clearFrom,
        clearBefore: task.clearBefore,
      },
      fetcher,
    );
    receipt.externalEffects = true;
    try {
      await call(service, "eva_patient_plan_annual_provider_finish", {
        p_task_id: task.taskId,
        p_lease_id: task.leaseId,
        p_outcome: result.outcome,
        p_receipt: result.outcome === "UPDATED" ? result.receipt : null,
        p_error_code: result.outcome === "UPDATED" ? null : result.code,
      });
      receipt.planAnnuals[
        result.outcome === "UPDATED" ? "updated" : result.outcome === "RETRY" ? "retry" : "manual"
      ] += 1;
    } catch {
      receipt.planAnnuals.failed += 1;
    }
  }

  // Unpaid fines: the database moves the rounds and hands exhausted ones to
  // the finance team; only reschedules (retries flag on) reach Asaas.
  const collection = record(
    await call(service, "eva_finance_contract_fine_collection_claim", {
      p_empresa_id: scope.empresaId,
      p_account_ref: connection.accountRef,
      p_limit: 10,
    }),
    "contract_fine_collection_claim_invalid",
  );
  if (collection.externalEffects !== false)
    throw new Error("contract_fine_collection_claim_invalid");
  receipt.fineCollection.handedToFinance = count(
    collection.handedToFinance,
    "contract_fine_collection_claim_invalid",
  );
  for (const task of rescheduleTasks(collection.reschedules)) {
    const result = await rescheduleAsaasFinePayment(
      {
        token: token.trim(),
        paymentId: task.providerPaymentId,
        dueDate: task.dueDate,
        amountCents: task.amountCents,
      },
      fetcher,
    );
    receipt.externalEffects = true;
    try {
      await call(service, "eva_finance_contract_fine_collection_finish", {
        p_task_id: task.taskId,
        p_lease_id: task.leaseId,
        p_outcome: result.outcome,
        p_receipt: result.outcome === "RESCHEDULED" ? result.receipt : null,
        p_error_code: result.outcome === "RESCHEDULED" ? null : result.code,
      });
      receipt.fineCollection[
        result.outcome === "RESCHEDULED"
          ? "rescheduled"
          : result.outcome === "RETRY"
            ? "retry"
            : "manual"
      ] += 1;
    } catch {
      // The lease expires and the next run sends the same due date again.
      receipt.fineCollection.failed += 1;
    }
  }
  return receipt;
}
