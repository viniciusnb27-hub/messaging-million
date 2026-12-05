import {
  type AsaasCustomerLock,
  type AsaasCustomerSelection,
  asaasCustomerList,
  resolveAsaasCustomer,
  selectAsaasCustomer,
} from "./asaas-customer.ts";
import { asaasApiBaseUrl, isAsaasPaymentHost } from "./asaas-environment.ts";
export type FetchLike = (input: string | URL | Request, init?: RequestInit) => Promise<Response>;

export type PatientSubscriptionInput = {
  token: string;
  externalReference: string;
  amountCents: number;
  dueDate: string;
  customer: { legalName: string; document: string; phone: string };
  /**
   * PIX (padrão, como sempre) ou cartão de crédito recorrente (20261031236000). No cartão a
   * assinatura é criada sem dados de cartão: o paciente informa o cartão na fatura do Asaas,
   * que guarda o token. A EVA nunca recebe nem envia número, validade ou CVV.
   */
  billingType?: PatientBillingType;
};

export type PatientBillingType = "PIX" | "CREDIT_CARD";

export function isPatientBillingType(value: unknown): value is PatientBillingType {
  return value === "PIX" || value === "CREDIT_CARD";
}

function billingTypeOf(input: Pick<PatientSubscriptionInput, "billingType">): PatientBillingType {
  if (input.billingType === undefined) return "PIX";
  if (!isPatientBillingType(input.billingType)) fail("invalid_input");
  return input.billingType;
}

export type PatientSubscriptionReceipt =
  | {
      status: "UNKNOWN";
      subscriptionId: string;
      customerId: string;
      payment: null;
    }
  | {
      status: "CREATED";
      subscriptionId: string;
      customerId: string;
      payment: {
        paymentId: string;
        invoiceUrl: string;
        amountCents: number;
        dueDate: string;
        externalReference: string;
        customerId: string;
        subscriptionId: string;
      };
    };

/**
 * Provider adapter errors expose only a stable code. A subscription/customer
 * POST may have reached Asaas even when the response was lost or malformed.
 */
export type AsaasPatientSubscriptionDiagnostic = {
  /** HTTP status Asaas answered, when it answered. */
  httpStatus?: number;
  /** Request path without query string; provider ids replaced by ":id". */
  path?: string;
};

export class AsaasPatientSubscriptionError extends Error {
  constructor(
    readonly code: string,
    public readonly externalEffectPossible = false,
    public readonly diagnostic: AsaasPatientSubscriptionDiagnostic = {},
  ) {
    super(`asaas_patient_subscription_${code}`);
    this.name = "AsaasPatientSubscriptionError";
  }
}

/** "/customers?cpfCnpj=…" -> "/customers"; "/subscriptions/sub_1/payments" -> "/subscriptions/:id/payments". */
export function asaasDiagnosticPath(path: string): string {
  return path
    .split("?")[0]
    .split("/")
    .map((segment) => (segment === "" || /^[A-Za-z]{1,40}$/.test(segment) ? segment : ":id"))
    .join("/");
}

export function isAsaasPatientSubscriptionExternalEffectPossible(error: unknown): boolean {
  return error instanceof AsaasPatientSubscriptionError && error.externalEffectPossible;
}

const MAX_RESPONSE_BYTES = 1_048_576;

function fail(
  code: string,
  externalEffectPossible = false,
  diagnostic: AsaasPatientSubscriptionDiagnostic = {},
): never {
  throw new AsaasPatientSubscriptionError(code, externalEffectPossible, diagnostic);
}

function object(value: unknown): Record<string, unknown> {
  if (!value || typeof value !== "object" || Array.isArray(value)) fail("invalid_response");
  return value as Record<string, unknown>;
}

function id(value: unknown): string {
  if (typeof value !== "string" || !value.trim() || value.length > 255 || /[\s\p{Cc}]/u.test(value))
    fail("invalid_identifier");
  return value;
}

function validDate(value: unknown): value is string {
  if (typeof value !== "string" || !/^\d{4}-\d{2}-\d{2}$/.test(value) || value.startsWith("0000"))
    return false;
  const parsed = new Date(`${value}T00:00:00.000Z`);
  return Number.isFinite(parsed.getTime()) && parsed.toISOString().slice(0, 10) === value;
}

function cents(value: unknown): number {
  if (typeof value !== "number" || !Number.isFinite(value) || value <= 0) fail("invalid_amount");
  const result = Math.round(value * 100);
  if (!Number.isSafeInteger(result) || Math.abs(value * 100 - result) > 1e-7)
    fail("invalid_amount");
  return result;
}

async function readJson(response: Response, externalEffectPossible: boolean): Promise<unknown> {
  const declaredBytes = Number(response.headers.get("content-length") ?? 0);
  if (Number.isFinite(declaredBytes) && declaredBytes > MAX_RESPONSE_BYTES)
    fail("response_too_large", externalEffectPossible);
  if (!response.body) fail("invalid_response", externalEffectPossible);
  const reader = response.body.getReader();
  const decoder = new TextDecoder();
  let size = 0;
  let text = "";
  try {
    while (true) {
      const { done, value } = await reader.read();
      if (done) break;
      size += value.byteLength;
      if (size > MAX_RESPONSE_BYTES) {
        await reader.cancel();
        fail("response_too_large", externalEffectPossible);
      }
      text += decoder.decode(value, { stream: true });
    }
    text += decoder.decode();
  } catch (error) {
    if (error instanceof AsaasPatientSubscriptionError) throw error;
    fail("response_unavailable", externalEffectPossible);
  } finally {
    reader.releaseLock();
  }
  try {
    return JSON.parse(text);
  } catch {
    fail("invalid_response", externalEffectPossible);
  }
}

async function request(
  fetcher: FetchLike,
  token: string,
  path: string,
  init?: RequestInit,
): Promise<unknown> {
  const externalEffectPossible = init?.method === "POST";
  let url: string;
  try {
    url = `${asaasApiBaseUrl()}${path}`;
  } catch {
    fail("environment_invalid");
  }
  let response: Response;
  try {
    response = await fetcher(url, {
      ...init,
      redirect: "error",
      signal: AbortSignal.timeout(15_000),
      headers: {
        accept: "application/json",
        "content-type": "application/json",
        access_token: token,
      },
    });
  } catch {
    fail("unavailable", externalEffectPossible, { path: asaasDiagnosticPath(path) });
  }
  if (!response.ok)
    fail(
      [400, 404, 422].includes(response.status) ? "rejected" : "unavailable",
      externalEffectPossible,
      { httpStatus: response.status, path: asaasDiagnosticPath(path) },
    );
  return await readJson(response, externalEffectPossible);
}

function listData(value: unknown): Record<string, unknown>[] {
  const result = object(value);
  if (!Array.isArray(result.data) || result.hasMore === true) fail("ambiguous_lookup");
  return result.data.map(object);
}

function validateCustomer(value: unknown, document: string): string {
  const customer = object(value);
  if (String(customer.cpfCnpj ?? "").replace(/\D/g, "") !== document) fail("customer_mismatch");
  return id(customer.id);
}

export type { AsaasCustomerSelection };

/** The shared choice (_shared/asaas-customer.ts) with this adapter's errors. */
export function selectAsaasPatientCustomer(
  values: unknown[],
  input: Pick<PatientSubscriptionInput, "externalReference" | "customer">,
): AsaasCustomerSelection {
  return selectAsaasCustomer(
    values,
    {
      document: input.customer.document,
      legalName: input.customer.legalName,
      externalReference: input.externalReference,
    },
    (code) => fail(code),
  );
}

/** "2026-10-27" -> "2026-11-27"; month ends clamp ("2026-01-31" -> "2026-02-28"). */
export function addOneCalendarMonth(date: string): string {
  const [year, month, day] = date.split("-").map(Number);
  const nextYear = month === 12 ? year + 1 : year;
  const nextMonth = month === 12 ? 1 : month + 1;
  const lastDay = new Date(Date.UTC(nextYear, nextMonth, 0)).getUTCDate();
  const pad = (value: number) => String(value).padStart(2, "0");
  return `${String(nextYear).padStart(4, "0")}-${pad(nextMonth)}-${pad(Math.min(day, lastDay))}`;
}

/**
 * Right after the POST, Asaas answers either with the requested first due
 * date or, when it already generated that first charge (a due date of today
 * in Brasília, as on 2026-10-27 23:17), with the date one MONTHLY cycle later.
 * Both are plain calendar dates (Asaas works in Brasília time): no clock or
 * timezone conversion is involved. Anything else is still a mismatch; the
 * first charge itself is then checked by exact due date in readFirstPayment.
 */
function isExpectedNextDueDate(value: unknown, firstDueDate: string): boolean {
  if (!validDate(value)) return false;
  return value === firstDueDate || value === addOneCalendarMonth(firstDueDate);
}

function validateSubscription(
  value: unknown,
  input: PatientSubscriptionInput,
  customerId?: string,
  validateFirstDueDate = true,
): { subscriptionId: string; customerId: string } {
  const subscription = object(value);
  const actualCustomerId = id(subscription.customer);
  if (
    (customerId !== undefined && actualCustomerId !== customerId) ||
    String(subscription.status ?? "") !== "ACTIVE" ||
    String(subscription.billingType ?? "") !== billingTypeOf(input) ||
    String(subscription.cycle ?? "") !== "MONTHLY" ||
    cents(subscription.value) !== input.amountCents ||
    (validateFirstDueDate && !isExpectedNextDueDate(subscription.nextDueDate, input.dueDate)) ||
    String(subscription.externalReference ?? "") !== input.externalReference
  )
    fail("subscription_mismatch");
  return { subscriptionId: id(subscription.id), customerId: actualCustomerId };
}

function trustedInvoiceUrl(value: unknown): string {
  if (typeof value !== "string" || value.length > 2048) fail("invoice_url_invalid");
  let parsed: URL;
  try {
    parsed = new URL(value);
  } catch {
    fail("invoice_url_invalid");
  }
  if (
    parsed.protocol !== "https:" ||
    !isAsaasPaymentHost(parsed.hostname) ||
    parsed.username ||
    parsed.password ||
    parsed.port ||
    parsed.hash
  )
    fail("invoice_url_invalid");
  return value;
}

async function readFirstPayment(
  input: PatientSubscriptionInput,
  fetcher: FetchLike,
  subscription: { subscriptionId: string; customerId: string },
  unissuableIsUnknown = false,
  overdueIsIssuable = false,
): Promise<PatientSubscriptionReceipt> {
  const listed = listData(
    await request(
      fetcher,
      input.token,
      `/subscriptions/${encodeURIComponent(subscription.subscriptionId)}/payments?limit=100&offset=0`,
    ),
  );
  const matches = listed.filter((payment) => {
    // A row tied to this subscription but carrying conflicting immutable
    // business keys is an integrity error, not a reason to select another row.
    if (String(payment.dueDate ?? "") !== input.dueDate) return false;
    if (
      String(payment.subscription ?? "") !== subscription.subscriptionId ||
      String(payment.customer ?? "") !== subscription.customerId ||
      String(payment.billingType ?? "") !== billingTypeOf(input) ||
      cents(payment.value) !== input.amountCents
    )
      fail("payment_mismatch");
    if (
      payment.externalReference != null &&
      String(payment.externalReference) !== input.externalReference
    )
      fail("payment_reference_mismatch");
    return true;
  });
  if (matches.length > 1) fail("ambiguous_payment");
  if (!matches.length) {
    return {
      status: "UNKNOWN",
      subscriptionId: subscription.subscriptionId,
      customerId: subscription.customerId,
      payment: null,
    };
  }
  const payment = matches[0];
  // The rule allows paying within 30 days: a recovering door may show an overdue charge.
  const issuable = ["PENDING", "RECEIVED", "CONFIRMED", ...(overdueIsIssuable ? ["OVERDUE"] : [])];
  if (!issuable.includes(String(payment.status ?? ""))) {
    // Reconciling after the due date: the subscription exists and its id must not be lost.
    if (unissuableIsUnknown)
      return {
        status: "UNKNOWN",
        subscriptionId: subscription.subscriptionId,
        customerId: subscription.customerId,
        payment: null,
      };
    fail("payment_not_issuable");
  }
  return {
    status: "CREATED",
    subscriptionId: subscription.subscriptionId,
    customerId: subscription.customerId,
    payment: {
      paymentId: id(payment.id),
      invoiceUrl: trustedInvoiceUrl(payment.invoiceUrl),
      amountCents: input.amountCents,
      dueDate: input.dueDate,
      externalReference: input.externalReference,
      customerId: subscription.customerId,
      subscriptionId: subscription.subscriptionId,
    },
  };
}

async function reconcileByReference(
  input: PatientSubscriptionInput,
  fetcher: FetchLike,
  knownSubscriptionId?: string,
  unissuableIsUnknown = false,
  overdueIsIssuable = false,
): Promise<PatientSubscriptionReceipt | null> {
  let candidate: Record<string, unknown>;
  if (knownSubscriptionId) {
    candidate = object(
      await request(
        fetcher,
        input.token,
        `/subscriptions/${encodeURIComponent(knownSubscriptionId)}`,
      ),
    );
  } else {
    const matches = listData(
      await request(
        fetcher,
        input.token,
        `/subscriptions?externalReference=${encodeURIComponent(input.externalReference)}&limit=100&offset=0`,
      ),
    );
    if (matches.length > 1) fail("ambiguous_lookup");
    if (!matches.length) return null;
    candidate = matches[0];
  }
  const selected = validateSubscription(candidate, input, undefined, false);
  if (knownSubscriptionId && selected.subscriptionId !== knownSubscriptionId)
    fail("subscription_mismatch");
  validateCustomer(
    await request(fetcher, input.token, `/customers/${encodeURIComponent(selected.customerId)}`),
    input.customer.document,
  );
  return await readFirstPayment(input, fetcher, selected, unissuableIsUnknown, overdueIsIssuable);
}

/** Create once, first reconciling by immutable reference; never blindly retry a POST. */
export async function issueAsaasPatientSubscription(
  input: PatientSubscriptionInput,
  fetcher: FetchLike = fetch,
  customerLock: AsaasCustomerLock | null = null,
  // A door whose customer data is typed by a third party: it never touches a customer it did not
  // create, so a CPF typed there cannot reach or rename another origin's record in the account.
  options: { ownCustomersOnly?: boolean } = {},
): Promise<PatientSubscriptionReceipt> {
  // Only the subscription POST can leave a charge behind; a customer created
  // before a failure is reused by the next attempt.
  let postAttempted = false;
  let subscriptionPostAnswered = false;
  try {
    if (
      !validDate(input.dueDate) ||
      !Number.isSafeInteger(input.amountCents) ||
      input.amountCents <= 0 ||
      // CPF for people; numeric CNPJ for "Empresa 1–4 vidas".
      !/^(?:\d{11}|\d{14})$/.test(input.customer.document) ||
      !input.externalReference.trim() ||
      input.externalReference.length > 255 ||
      (input.billingType !== undefined && !isPatientBillingType(input.billingType))
    )
      fail("invalid_input");
    const existing = await reconcileByReference(input, fetcher);
    if (existing) return existing;

    const wanted = {
      document: input.customer.document,
      legalName: input.customer.legalName,
      externalReference: input.externalReference,
    };
    const resolved = await resolveAsaasCustomer({
      wanted,
      fail: (code) => fail(code),
      lock: customerLock,
      search: async () => {
        const found = asaasCustomerList(
          await request(
            fetcher,
            input.token,
            `/customers?cpfCnpj=${encodeURIComponent(input.customer.document)}&limit=100&offset=0`,
          ),
          (code) => fail(code),
        );
        return options.ownCustomersOnly
          ? found.filter(
              (customer) => object(customer).externalReference === input.externalReference,
            )
          : found;
      },
      read: (customerId) =>
        request(fetcher, input.token, `/customers/${encodeURIComponent(customerId)}`),
      // Cliente reaproveitado com outro nome no Asaas: manda o nome da EVA uma vez (nunca o CPF).
      rename: options.ownCustomersOnly
        ? undefined
        : (customerId, name) =>
            request(fetcher, input.token, `/customers/${encodeURIComponent(customerId)}`, {
              method: "POST",
              body: JSON.stringify({ name }),
            }),
      create: () =>
        request(fetcher, input.token, "/customers", {
          method: "POST",
          body: JSON.stringify({
            name: input.customer.legalName,
            cpfCnpj: input.customer.document,
            mobilePhone: input.customer.phone,
            notificationDisabled: true,
            externalReference: input.externalReference,
          }),
        }),
    });
    const selection = resolved.selection;
    if (selection && selection.candidates + selection.deletedIgnored > 1)
      // Provider id, rule and counts only: no CPF, name or phone in logs.
      console.log(
        JSON.stringify({
          event: "asaas_patient_customer_selected",
          customerId: selection.customerId,
          reason: selection.reason,
          candidates: selection.candidates,
          deletedIgnored: selection.deletedIgnored,
        }),
      );
    const customerId = resolved.customerId;

    postAttempted = true;
    const created = await request(fetcher, input.token, "/subscriptions", {
      method: "POST",
      body: JSON.stringify({
        customer: customerId,
        billingType: billingTypeOf(input),
        value: input.amountCents / 100,
        nextDueDate: input.dueDate,
        cycle: "MONTHLY",
        externalReference: input.externalReference,
      }),
    });
    subscriptionPostAnswered = true;
    const selected = validateSubscription(created, input, customerId);
    const firstCharge = await readFirstPayment(input, fetcher, selected);
    return firstCharge;
  } catch (error) {
    // Nothing that charges reached Asaas yet (a customer POST at most).
    if (!postAttempted) {
      if (error instanceof AsaasPatientSubscriptionError)
        throw new AsaasPatientSubscriptionError(error.code, false, error.diagnostic);
      throw error;
    }
    // Asaas validated and refused the subscription (400/404/422): nothing was created.
    if (
      !subscriptionPostAnswered &&
      error instanceof AsaasPatientSubscriptionError &&
      error.code === "rejected" &&
      [400, 404, 422].includes(error.diagnostic.httpStatus ?? 0)
    )
      throw new AsaasPatientSubscriptionError(error.code, false, error.diagnostic);
    if (error instanceof AsaasPatientSubscriptionError)
      throw new AsaasPatientSubscriptionError(error.code, true, error.diagnostic);
    throw new AsaasPatientSubscriptionError("post_outcome_unknown", true);
  }
}

/** Read-only recovery: absence is never converted into another provider POST. */
export async function reconcileAsaasPatientSubscription(
  input: PatientSubscriptionInput & { subscriptionId?: string },
  fetcher: FetchLike = fetch,
  options: { unissuableIsUnknown?: boolean; overdueIsIssuable?: boolean } = {},
): Promise<PatientSubscriptionReceipt | null> {
  if (
    !validDate(input.dueDate) ||
    !Number.isSafeInteger(input.amountCents) ||
    input.amountCents <= 0 ||
    (input.billingType !== undefined && !isPatientBillingType(input.billingType))
  )
    fail("invalid_input");
  return await reconcileByReference(
    input,
    fetcher,
    input.subscriptionId,
    options.unissuableIsUnknown === true,
    options.overdueIsIssuable === true,
  );
}

export type AsaasSubscriptionMoveResult = {
  outcome: "APPLIED" | "RETRY" | "MANUAL";
  code: string;
  /** True once the POST was sent: Asaas may have changed even without a usable answer. */
  attempted: boolean;
};

/**
 * Moves the next charge of a subscription anchored on the first payment. Writing
 * the same date twice changes nothing, so a lost answer is simply repeated. An
 * open charge of the old cycle is never deleted here: it goes to a person.
 */
export async function moveAsaasSubscriptionNextDueDate(
  input: {
    token: string;
    subscriptionId: string;
    customerId: string;
    externalReference: string;
    nextDueDate: string;
  },
  fetcher: FetchLike = fetch,
): Promise<AsaasSubscriptionMoveResult> {
  if (!validDate(input.nextDueDate))
    return { outcome: "MANUAL", code: "invalid_input", attempted: false };
  const path = `/subscriptions/${encodeURIComponent(input.subscriptionId)}`;
  let attempted = false;
  try {
    attempted = true;
    const body = object(
      await request(fetcher, input.token, path, {
        method: "POST",
        body: JSON.stringify({ nextDueDate: input.nextDueDate, updatePendingPayments: false }),
      }),
    );
    if (
      body.id !== input.subscriptionId ||
      body.deleted === true ||
      body.customer !== input.customerId ||
      body.status !== "ACTIVE" ||
      (body.externalReference != null && body.externalReference !== input.externalReference)
    )
      return { outcome: "MANUAL", code: "receipt_mismatch", attempted };
    if (body.nextDueDate !== input.nextDueDate)
      return { outcome: "RETRY", code: "next_due_date_not_applied", attempted };
    const charges = listData(
      await request(fetcher, input.token, `${path}/payments?limit=100&offset=0`),
    );
    const oldCycleOpen = charges.some(
      (charge) =>
        ["PENDING", "OVERDUE"].includes(String(charge.status ?? "")) &&
        String(charge.dueDate ?? "") < input.nextDueDate,
    );
    if (oldCycleOpen) return { outcome: "MANUAL", code: "old_cycle_charge_open", attempted };
    return { outcome: "APPLIED", code: "next_due_date_applied", attempted };
  } catch (error) {
    if (error instanceof AsaasPatientSubscriptionError)
      return {
        outcome: "RETRY",
        code: /^[a-z0-9_]{1,80}$/.test(error.code) ? error.code : "provider_error",
        attempted,
      };
    throw error;
  }
}

export type AsaasPaymentPix = {
  /** PNG image, base64 without the data: prefix. */
  qrCodeBase64: string;
  /** PIX "copia e cola" (EMV BR Code). */
  copyPaste: string;
  /** ISO 8601 with the Brasília offset, or null when Asaas sends none. */
  expiresAt: string | null;
};

const PNG_BASE64 = /^iVBORw0KGgo[A-Za-z0-9+/]+={0,2}$/;
const MAX_QR_BASE64 = 200_000;

function crc16(value: string): string {
  let crc = 0xffff;
  for (let index = 0; index < value.length; index += 1) {
    crc ^= value.charCodeAt(index) << 8;
    for (let bit = 0; bit < 8; bit += 1)
      crc = crc & 0x8000 ? ((crc << 1) ^ 0x1021) & 0xffff : (crc << 1) & 0xffff;
  }
  return crc.toString(16).toUpperCase().padStart(4, "0");
}

/** A BR Code: printable ASCII, "000201" header and a matching CRC16 (tag 63). */
export function isValidPixCopyPaste(value: unknown): value is string {
  if (typeof value !== "string" || value.length < 50 || value.length > 512) return false;
  if (!/^000201[\x20-\x7E]+6304[0-9A-Fa-f]{4}$/.test(value)) return false;
  return crc16(value.slice(0, -4)) === value.slice(-4).toUpperCase();
}

export function isValidPixQrCodeBase64(value: unknown): value is string {
  return (
    typeof value === "string" &&
    value.length >= 100 &&
    value.length <= MAX_QR_BASE64 &&
    value.length % 4 === 0 &&
    PNG_BASE64.test(value)
  );
}

function pixExpiresAt(value: unknown): string | null {
  // Asaas: "2026-10-30 23:59:59", Brasília local time.
  if (typeof value !== "string") return null;
  const match = /^(\d{4}-\d{2}-\d{2})[ T](\d{2}:\d{2}:\d{2})$/.exec(value);
  if (!match || !validDate(match[1])) return null;
  return `${match[1]}T${match[2]}-03:00`;
}

/**
 * Read-only: the QR code and "copia e cola" of one existing Asaas payment.
 * The token never leaves the server and the payload is never logged.
 */
export async function readAsaasPaymentPixQrCode(
  input: { token: string; paymentId: string },
  fetcher: FetchLike = fetch,
): Promise<AsaasPaymentPix> {
  const paymentId = id(input.paymentId);
  if (!/^[A-Za-z0-9_-]{1,100}$/.test(paymentId)) fail("invalid_identifier");
  const result = object(
    await request(fetcher, input.token, `/payments/${encodeURIComponent(paymentId)}/pixQrCode`),
  );
  if (
    result.success === false ||
    !isValidPixQrCodeBase64(result.encodedImage) ||
    !isValidPixCopyPaste(result.payload)
  )
    fail("pix_invalid");
  return {
    qrCodeBase64: result.encodedImage,
    copyPaste: result.payload,
    expiresAt: pixExpiresAt(result.expirationDate),
  };
}
