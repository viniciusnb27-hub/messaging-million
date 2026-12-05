import { isAsaasPaymentHost } from "./asaas-environment.ts";
export type AsaasPaymentEventCategory = "CONFIRMED" | "RECEIVED" | "REVIEW_REQUIRED" | "OBSERVE";

export type NormalizedAsaasPaymentEvent = {
  eventId: string;
  eventType: string;
  paymentId: string;
  paymentStatus: string;
  grossAmountCents: number;
  netAmountCents: number | null;
  externalReference: string | null;
  paymentDate: string | null;
  subscriptionId?: string | null;
  customerId?: string | null;
  dueDate?: string | null;
  paymentUrl?: string;
  category: AsaasPaymentEventCategory;
};

function invalid(): never {
  throw new TypeError("invalid_asaas_payment_event");
}

function record(value: unknown): Record<string, unknown> {
  if (value === null || typeof value !== "object" || Array.isArray(value)) return invalid();
  const prototype = Object.getPrototypeOf(value);
  if (prototype !== Object.prototype && prototype !== null) return invalid();
  // Parsed JSON has data properties only. Do not evaluate payload getters.
  if (
    Object.values(Object.getOwnPropertyDescriptors(value)).some(
      (property) => !("value" in property),
    )
  ) {
    return invalid();
  }
  return value as Record<string, unknown>;
}

function identifier(value: unknown): string {
  if (
    typeof value !== "string" ||
    value.length === 0 ||
    value.length > 255 ||
    /\s/.test(value) ||
    [...value].some((character) => character.charCodeAt(0) < 32 || character.charCodeAt(0) === 127)
  ) {
    return invalid();
  }
  return value;
}

function token(value: unknown): string {
  const result = identifier(value);
  if (result.length > 100 || !/^[A-Z][A-Z0-9_]*$/.test(result)) return invalid();
  return result;
}

function cents(value: unknown): number {
  if (typeof value !== "number" && typeof value !== "string") return invalid();
  // Above this conservative IEEE-754 bound, adjacent cents can collapse into
  // the same Number before validation. Larger exact amounts must arrive as strings.
  if (
    typeof value === "number" &&
    (!Number.isFinite(value) || Object.is(value, -0) || Math.abs(value) >= 2 ** 45)
  )
    return invalid();
  const decimal = String(value);
  if (decimal.length > 32 || !/^(?:0|[1-9]\d*)(?:\.\d{1,2})?$/.test(decimal)) return invalid();
  const [whole, fraction = ""] = decimal.split(".");
  const result = BigInt(whole) * 100n + BigInt(fraction.padEnd(2, "0"));
  if (result > BigInt(Number.MAX_SAFE_INTEGER)) return invalid();
  return Number(result);
}

function date(value: unknown): string | null {
  if (value === undefined || value === null) return null;
  if (typeof value !== "string" || !/^\d{4}-\d{2}-\d{2}$/.test(value) || value.startsWith("0000"))
    return invalid();
  const parsed = new Date(`${value}T00:00:00.000Z`);
  if (!Number.isFinite(parsed.getTime()) || parsed.toISOString().slice(0, 10) !== value)
    return invalid();
  return value;
}

function paymentUrl(value: unknown): string {
  if (
    typeof value !== "string" ||
    value.length === 0 ||
    value.length > 2048 ||
    /[\p{Cc} ]/u.test(value)
  )
    return invalid();
  let parsed: URL;
  try {
    parsed = new URL(value);
  } catch {
    return invalid();
  }
  if (
    parsed.protocol !== "https:" ||
    !isAsaasPaymentHost(parsed.hostname) ||
    parsed.username ||
    parsed.password ||
    parsed.port ||
    parsed.hash
  )
    return invalid();
  return value;
}

/** Pure inbound normalization. Categories convey evidence, never permission to grant benefits. */
export function normalizeAsaasPaymentEvent(input: unknown): NormalizedAsaasPaymentEvent {
  const event = record(input);
  const payment = record(event.payment);
  const eventType = token(event.event);
  if (!/^PAYMENT_[A-Z0-9_]+$/.test(eventType)) return invalid();
  const paymentStatus = token(payment.status);
  let category: AsaasPaymentEventCategory = "OBSERVE";
  if (eventType === "PAYMENT_CONFIRMED" || eventType === "PAYMENT_RECEIVED") {
    const expected = eventType === "PAYMENT_CONFIRMED" ? "CONFIRMED" : "RECEIVED";
    if (paymentStatus !== expected) return invalid();
    category = expected;
  } else if (
    /REFUND|CHARGEBACK/.test(eventType) ||
    eventType === "PAYMENT_RECEIVED_IN_CASH_UNDONE"
  ) {
    category = "REVIEW_REQUIRED";
  }
  // Preserve the pre-monthly DTO byte-for-byte for one-off payments. Asaas has
  // historically supplied customer/dueDate/invoiceUrl on avulso events too,
  // but those fields were not part of the inbox hash contract.
  const monthly = payment.subscription != null;
  return {
    eventId: identifier(event.id),
    eventType,
    paymentId: identifier(payment.id),
    paymentStatus,
    grossAmountCents: cents(payment.value),
    netAmountCents: payment.netValue == null ? null : cents(payment.netValue),
    externalReference:
      payment.externalReference == null ? null : identifier(payment.externalReference),
    paymentDate: date(payment.paymentDate),
    ...(monthly ? { subscriptionId: identifier(payment.subscription) } : {}),
    ...(monthly && payment.customer != null ? { customerId: identifier(payment.customer) } : {}),
    ...(monthly && payment.dueDate != null ? { dueDate: date(payment.dueDate) } : {}),
    ...(monthly && payment.invoiceUrl != null
      ? { paymentUrl: paymentUrl(payment.invoiceUrl) }
      : {}),
    category,
  };
}
