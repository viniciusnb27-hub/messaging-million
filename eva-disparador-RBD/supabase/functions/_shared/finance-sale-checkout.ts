import {
  type AsaasCustomerLock,
  asaasCustomerList,
  resolveAsaasCustomer,
} from "./asaas-customer.ts";
import { asaasApiBaseUrl, isAsaasPaymentHost } from "./asaas-environment.ts";
export type FetchLike = (input: string | URL | Request, init?: RequestInit) => Promise<Response>;

export type CheckoutProviderInput = {
  token: string;
  externalReference: string;
  amountCents: number;
  dueDate: string;
  customer: { legalName: string; document: string; phone: string };
};

export type CheckoutReceipt = {
  customerId: string;
  paymentId: string;
  checkoutUrl: string;
  amountCents: number;
  currency: "BRL";
  externalReference: string;
};

/** A POST may have reached Asaas even when no usable receipt came back.  Keep
 * that fact separate from ordinary, retryable pre-dispatch read failures. */
export class AsaasCheckoutError extends Error {
  constructor(
    code: string,
    public readonly externalEffectPossible = false,
  ) {
    super(`asaas_checkout_${code}`);
    this.name = "AsaasCheckoutError";
  }
}

export function isAsaasCheckoutExternalEffectPossible(error: unknown): boolean {
  return error instanceof AsaasCheckoutError && error.externalEffectPossible;
}

function bad(message: string, externalEffectPossible = false): never {
  throw new AsaasCheckoutError(message, externalEffectPossible);
}

function object(value: unknown): Record<string, unknown> {
  if (!value || typeof value !== "object" || Array.isArray(value)) bad("invalid_response");
  return value as Record<string, unknown>;
}

function cents(value: unknown): number {
  if (typeof value !== "number" || !Number.isFinite(value) || value <= 0) bad("invalid_amount");
  const result = Math.round(value * 100);
  // Decimal provider values such as 49.90 can be represented as 49.899… in
  // binary; accept only that harmless representation error, never fractions
  // of a cent or unsafe totals.
  if (!Number.isSafeInteger(result) || Math.abs(value * 100 - result) > 1e-7) bad("invalid_amount");
  return result;
}

function id(value: unknown): string {
  if (typeof value !== "string" || !value.trim() || value.length > 255) bad("invalid_identifier");
  return value;
}

async function readResponseText(
  response: Response,
  externalEffectPossible: boolean,
): Promise<string> {
  const maxBytes = 1_048_576;
  const contentLength = Number(response.headers.get("content-length") ?? 0);
  if (Number.isFinite(contentLength) && contentLength > maxBytes)
    bad("response_too_large", externalEffectPossible);
  if (!response.body) return "";
  const reader = response.body.getReader();
  const decoder = new TextDecoder();
  let bytes = 0;
  let text = "";
  try {
    while (true) {
      const { done, value } = await reader.read();
      if (done) break;
      bytes += value.byteLength;
      if (bytes > maxBytes) {
        await reader.cancel();
        bad("response_too_large", externalEffectPossible);
      }
      text += decoder.decode(value, { stream: true });
    }
    return text + decoder.decode();
  } finally {
    reader.releaseLock();
  }
}

async function request(fetcher: FetchLike, token: string, path: string, init?: RequestInit) {
  const externalEffectPossible = init?.method === "POST";
  const url = `${asaasApiBaseUrl()}${path}`;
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
    bad("unavailable", externalEffectPossible);
  }
  if (!response.ok)
    bad(
      response.status === 400 || response.status === 404 || response.status === 422
        ? "rejected"
        : "unavailable",
      externalEffectPossible,
    );
  const text = await readResponseText(response, externalEffectPossible);
  try {
    return JSON.parse(text);
  } catch {
    bad("invalid_response", externalEffectPossible);
  }
}

function firstData(value: unknown): Record<string, unknown> | null {
  const response = object(value);
  const data = response.data;
  if (!Array.isArray(data) || response.hasMore === true || data.length > 1) bad("ambiguous_lookup");
  return data.length ? object(data[0]) : null;
}

function validateCustomer(value: unknown, document: string): string {
  const record = object(value);
  if (String(record.cpfCnpj ?? "") !== document) bad("customer_mismatch");
  return id(record.id);
}

function validatePayment(
  value: unknown,
  input: CheckoutProviderInput,
  customerId: string,
): CheckoutReceipt {
  const record = object(value);
  if (!["PENDING", "RECEIVED", "CONFIRMED"].includes(String(record.status)))
    bad("payment_not_issuable");
  if (
    id(record.customer) !== customerId ||
    String(record.externalReference ?? "") !== input.externalReference ||
    cents(record.value) !== input.amountCents ||
    String(record.currency ?? "BRL") !== "BRL" ||
    (record.billingType != null && String(record.billingType) !== "PIX") ||
    (record.dueDate != null && String(record.dueDate) !== input.dueDate)
  )
    bad("receipt_mismatch");
  const checkoutUrl = record.invoiceUrl;
  if (typeof checkoutUrl !== "string" || !checkoutUrl.trim()) bad("checkout_url_invalid");
  let parsed: URL;
  try {
    parsed = new URL(checkoutUrl);
  } catch {
    bad("checkout_url_invalid");
  }
  if (
    parsed.protocol !== "https:" ||
    !isAsaasPaymentHost(parsed.hostname) ||
    parsed.username ||
    parsed.password ||
    parsed.port ||
    checkoutUrl.length > 2048
  )
    bad("checkout_url_invalid");
  return {
    customerId,
    paymentId: id(record.id),
    checkoutUrl,
    amountCents: input.amountCents,
    currency: "BRL",
    externalReference: input.externalReference,
  };
}

/** Safe provider adapter: query by immutable reference before POST and validate
 * the provider receipt. Callers mark an ambiguous network/provider outcome UNKNOWN. */
export async function issueAsaasSaleCheckout(
  input: CheckoutProviderInput,
  fetcher: FetchLike = fetch,
  customerLock: AsaasCustomerLock | null = null,
): Promise<CheckoutReceipt> {
  // Only the payment POST can leave a charge behind; a customer created before
  // a failure is reused by the next attempt.
  let postAttempted = false;
  let paymentPostAnswered = false;
  try {
    const existing = firstData(
      await request(
        fetcher,
        input.token,
        `/payments?externalReference=${encodeURIComponent(input.externalReference)}`,
      ),
    );
    let customerId: string;
    if (existing) {
      customerId = id(existing.customer);
      const customer = await request(
        fetcher,
        input.token,
        `/customers/${encodeURIComponent(customerId)}`,
      );
      validateCustomer(customer, input.customer.document);
      return validatePayment(existing, input, customerId);
    }
    // One customer per CPF/CNPJ (_shared/asaas-customer.ts): old duplicates in
    // the account are chosen deterministically instead of failing the sale.
    customerId = (
      await resolveAsaasCustomer({
        wanted: {
          document: input.customer.document,
          legalName: input.customer.legalName,
          externalReference: input.externalReference,
        },
        fail: (code) => bad(code),
        lock: customerLock,
        search: async () =>
          asaasCustomerList(
            await request(
              fetcher,
              input.token,
              `/customers?cpfCnpj=${encodeURIComponent(input.customer.document)}&limit=100&offset=0`,
            ),
            (code) => bad(code),
          ),
        read: (id) => request(fetcher, input.token, `/customers/${encodeURIComponent(id)}`),
        // Cliente reaproveitado com outro nome no Asaas: manda o nome da EVA uma vez (nunca o CPF).
        rename: (id, name) =>
          request(fetcher, input.token, `/customers/${encodeURIComponent(id)}`, {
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
      })
    ).customerId;
    postAttempted = true;
    const payment = await request(fetcher, input.token, "/payments", {
      method: "POST",
      body: JSON.stringify({
        customer: customerId,
        billingType: "PIX",
        value: input.amountCents / 100,
        dueDate: input.dueDate,
        externalReference: input.externalReference,
      }),
    });
    paymentPostAnswered = true;
    return validatePayment(payment, input, customerId);
  } catch (error) {
    // Nothing that charges reached Asaas yet (a customer POST at most), or Asaas
    // validated and refused the payment (400/404/422): nothing was created.
    if (
      !postAttempted ||
      (!paymentPostAnswered &&
        error instanceof AsaasCheckoutError &&
        error.message === "asaas_checkout_rejected")
    ) {
      if (error instanceof AsaasCheckoutError)
        throw new AsaasCheckoutError(error.message.replace(/^asaas_checkout_/, ""), false);
      throw error;
    }
    if (error instanceof AsaasCheckoutError)
      throw new AsaasCheckoutError(error.message.replace(/^asaas_checkout_/, ""), true);
    throw new AsaasCheckoutError("post_outcome_unknown", true);
  }
}

/** Read-only recovery path. Absence is deliberately not converted into POST. */
export async function reconcileAsaasSaleCheckout(
  input: CheckoutProviderInput,
  fetcher: FetchLike = fetch,
): Promise<CheckoutReceipt | null> {
  const existing = firstData(
    await request(
      fetcher,
      input.token,
      `/payments?externalReference=${encodeURIComponent(input.externalReference)}`,
    ),
  );
  if (!existing) return null;
  const customerId = id(existing.customer);
  validateCustomer(
    await request(fetcher, input.token, `/customers/${encodeURIComponent(customerId)}`),
    input.customer.document,
  );
  return validatePayment(existing, input, customerId);
}
