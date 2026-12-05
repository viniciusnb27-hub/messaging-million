// Cobrança SaaS do GestorFlow na conta Asaas da Yatta: a mesma conta manda ao
// asaas-webhook os eventos do financeiro da EVA e os das faturas gf-saas:<invoiceId>.
// Estes não entram no inbox do financeiro (nada de correlação com
// eva_finance_*): vão direto para gestor.saas_apply_payment_event, que confere
// conta, id da cobrança e valor e dá a baixa em platform_tenant_invoices.

import {
  classifyAsaasEvent,
  isIdentifier,
  parseAsaasCents,
  type FlowAsaasEventCategory,
} from "./gestor/asaas-webhook.ts";

export type GfSaasPaymentEvent = {
  eventId: string;
  eventType: string;
  paymentId: string;
  paymentStatus: string;
  valueCents: number;
  paymentDate: string | null;
  externalReference: string;
  category: FlowAsaasEventCategory;
};

const GF_SAAS_PREFIX = "gf-saas:";
const GF_SAAS_REFERENCE = /^gf-saas:[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/;
const EVENT_TOKEN = /^[A-Z][A-Z0-9_]{0,99}$/;

function invalid(): never {
  throw new TypeError("invalid_gf_saas_event");
}

function paymentOf(payload: unknown): Record<string, unknown> | null {
  if (payload === null || typeof payload !== "object" || Array.isArray(payload)) return null;
  const payment = (payload as Record<string, unknown>).payment;
  return payment !== null && typeof payment === "object" && !Array.isArray(payment)
    ? (payment as Record<string, unknown>)
    : null;
}

export function isGfSaasPayload(payload: unknown): boolean {
  const reference = paymentOf(payload)?.externalReference;
  return typeof reference === "string" && reference.startsWith(GF_SAAS_PREFIX);
}

function eventToken(value: unknown): string {
  return typeof value === "string" && EVENT_TOKEN.test(value) ? value : invalid();
}

/** Normalização pura; lança TypeError em evento que não dá para usar. */
export function parseGfSaasEvent(payload: unknown): GfSaasPaymentEvent {
  const payment = paymentOf(payload) ?? invalid();
  const event = payload as Record<string, unknown>;
  const eventType = eventToken(event.event);
  if (!eventType.startsWith("PAYMENT_")) return invalid();
  const paymentStatus = eventToken(payment.status);
  const reference = payment.externalReference;
  if (typeof reference !== "string" || !GF_SAAS_REFERENCE.test(reference)) return invalid();
  if (!isIdentifier(event.id) || !isIdentifier(payment.id)) return invalid();
  const paymentDate = payment.paymentDate ?? payment.confirmedDate ?? null;
  if (
    paymentDate !== null &&
    (typeof paymentDate !== "string" || !/^\d{4}-\d{2}-\d{2}$/.test(paymentDate))
  ) {
    return invalid();
  }
  return {
    eventId: event.id,
    eventType,
    paymentId: payment.id,
    paymentStatus,
    valueCents: parseAsaasCents(payment.value),
    paymentDate,
    externalReference: reference,
    category: classifyAsaasEvent(eventType, paymentStatus),
  };
}
