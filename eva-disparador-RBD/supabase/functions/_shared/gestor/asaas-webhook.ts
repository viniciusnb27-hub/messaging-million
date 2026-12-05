// Webhook do Asaas no EVA Flow. Segue o modelo da EVA principal
// (supabase/functions/_shared/asaas-webhook-*.ts na raiz do repositório):
// header `asaas-access-token` conferido no SQL contra o token do Vault da
// organização (gestor_asaas_webhook_token:<org>), inbox idempotente pelo id do
// evento e baixa assíncrona no integration-worker. Aqui fica só o que é do
// Asaas (asaasWebhookAdapter); o handler HTTP comum está em payment-webhook.ts.
//
// A organização vem do externalReference `flow:<organization_id>:<receivable_id>`
// (contrato em docs/28_FLOW_CELOMAR_CONTRATOS.md). Nenhum token ou chave é
// registrado em log, devolvido em resposta ou gravado no inbox.
//
// O corpo do webhook não é a fonte da verdade: antes de gravar o evento (e,
// portanto, antes da baixa no integration-worker), o pagamento é lido por GET
// na API do Asaas com a conta da organização (credencial do Vault), e o status
// e o valor gravados são os da API.

import { AsaasClient } from "./asaas-client.ts";
import {
  loadVaultCredentials,
  type OrganizationTokenVerification,
  type PaymentWebhookAdapter,
  type ServiceClientLike,
} from "./payment-gateway-core.ts";

export type FlowAsaasEventCategory =
  | "PAYMENT"
  | "REVERSAL"
  | "CHARGEBACK"
  | "REVIEW"
  | "OVERDUE"
  | "CANCELLED"
  | "RESTORED"
  | "OBSERVE";

/** Mesmo vocabulário do AsaasProvider (frente 1, packages/integrations). */
export type FlowChargeStatus = "PENDING" | "PAID" | "REFUNDED" | "CHARGEBACK" | "CANCELLED";
export type FlowPaymentEventType =
  | "CHARGE_CREATED"
  | "CHARGE_PENDING"
  | "PAYMENT_CONFIRMED"
  | "PAYMENT_SETTLED"
  | "CHARGE_CANCELLED"
  | "REFUND_CONFIRMED"
  | "CHARGEBACK";

export type NormalizedFlowAsaasEvent = {
  eventId: string;
  eventType: string;
  paymentId: string;
  paymentStatus: string;
  billingType: string | null;
  valueCents: number;
  netValueCents: number | null;
  originalValueCents: number | null;
  externalReference: string;
  organizationId: string;
  receivableId: string;
  paymentDate: string | null;
  dueDate: string | null;
  flowEventType: FlowPaymentEventType | null;
  flowChargeStatus: FlowChargeStatus | null;
  category: FlowAsaasEventCategory;
};

export type ParsedAsaasWebhook =
  | { kind: "FLOW"; event: NormalizedFlowAsaasEvent }
  // Evento de outra origem na mesma conta Asaas: descartado sem guardar nada.
  | { kind: "UNROUTED"; reason: "not_flow" | "invalid_flow_reference" };

export const ASAAS_WEBHOOK_MAX_BODY_BYTES = 256_000;

const FLOW_REFERENCE =
  /^flow:([0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}):([0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12})$/i;

function invalid(): never {
  throw new TypeError("invalid_asaas_webhook_payload");
}

function record(value: unknown): Record<string, unknown> {
  if (value === null || typeof value !== "object" || Array.isArray(value)) return invalid();
  const prototype = Object.getPrototypeOf(value) as unknown;
  if (prototype !== Object.prototype && prototype !== null) return invalid();
  // JSON parseado só tem propriedades de dados; não avaliar getters do payload.
  if (
    Object.values(Object.getOwnPropertyDescriptors(value)).some(
      (property) => !("value" in property),
    )
  ) {
    return invalid();
  }
  return value as Record<string, unknown>;
}

export function isIdentifier(value: unknown): value is string {
  return (
    typeof value === "string" &&
    value.length > 0 &&
    value.length <= 255 &&
    !/\s|\p{Cc}/u.test(value)
  );
}

function identifier(value: unknown): string {
  return isIdentifier(value) ? value : invalid();
}

function token(value: unknown): string {
  const result = identifier(value);
  if (result.length > 100 || !/^[A-Z][A-Z0-9_]*$/.test(result)) return invalid();
  return result;
}

function optionalToken(value: unknown): string | null {
  return value === undefined || value === null ? null : token(value);
}

/** Reais (número ou texto com até 2 casas) para centavos inteiros, sem ponto flutuante. */
export function parseAsaasCents(value: unknown): number {
  if (typeof value !== "number" && typeof value !== "string") return invalid();
  if (
    typeof value === "number" &&
    (!Number.isFinite(value) || Object.is(value, -0) || Math.abs(value) >= 2 ** 45)
  ) {
    return invalid();
  }
  const decimal = String(value);
  if (decimal.length > 32 || !/^(?:0|[1-9]\d*)(?:\.\d{1,2})?$/.test(decimal)) return invalid();
  const [whole, fraction = ""] = decimal.split(".");
  const result = BigInt(whole) * 100n + BigInt(fraction.padEnd(2, "0"));
  if (result > BigInt(Number.MAX_SAFE_INTEGER)) return invalid();
  return Number(result);
}

function optionalCents(value: unknown): number | null {
  return value === undefined || value === null ? null : parseAsaasCents(value);
}

function date(value: unknown): string | null {
  if (value === undefined || value === null) return null;
  if (typeof value !== "string" || !/^\d{4}-\d{2}-\d{2}$/.test(value) || value.startsWith("0000")) {
    return invalid();
  }
  const parsed = new Date(`${value}T00:00:00.000Z`);
  if (!Number.isFinite(parsed.getTime()) || parsed.toISOString().slice(0, 10) !== value) {
    return invalid();
  }
  return value;
}

/** `flow:<organization_id>:<receivable_installment_id>` em minúsculas, ou null. */
export function parseFlowExternalReference(
  value: unknown,
): { organizationId: string; receivableId: string } | null {
  if (typeof value !== "string") return null;
  const match = FLOW_REFERENCE.exec(value);
  if (!match) return null;
  return { organizationId: match[1].toLowerCase(), receivableId: match[2].toLowerCase() };
}

// Mapeamento idêntico ao de packages/integrations/src/asaas-provider.ts
// (frente 1). Vencida continua pagável no Asaas: OVERDUE = PENDING.
const ASAAS_STATUS_MAP: Record<string, FlowChargeStatus> = {
  PENDING: "PENDING",
  AWAITING_RISK_ANALYSIS: "PENDING",
  OVERDUE: "PENDING",
  DUNNING_REQUESTED: "PENDING",
  CONFIRMED: "PAID",
  RECEIVED: "PAID",
  RECEIVED_IN_CASH: "PAID",
  DUNNING_RECEIVED: "PAID",
  REFUND_REQUESTED: "PAID",
  REFUND_IN_PROGRESS: "PAID",
  REFUNDED: "REFUNDED",
  CHARGEBACK_REQUESTED: "CHARGEBACK",
  CHARGEBACK_DISPUTE: "CHARGEBACK",
  AWAITING_CHARGEBACK_REVERSAL: "CHARGEBACK",
};

const ASAAS_EVENT_MAP: Record<string, FlowPaymentEventType> = {
  PAYMENT_CREATED: "CHARGE_CREATED",
  PAYMENT_UPDATED: "CHARGE_PENDING",
  PAYMENT_OVERDUE: "CHARGE_PENDING",
  PAYMENT_RESTORED: "CHARGE_PENDING",
  PAYMENT_CONFIRMED: "PAYMENT_CONFIRMED",
  PAYMENT_RECEIVED: "PAYMENT_SETTLED",
  PAYMENT_RECEIVED_IN_CASH: "PAYMENT_SETTLED",
  PAYMENT_DELETED: "CHARGE_CANCELLED",
  PAYMENT_REFUNDED: "REFUND_CONFIRMED",
  PAYMENT_CHARGEBACK_REQUESTED: "CHARGEBACK",
  PAYMENT_CHARGEBACK_DISPUTE: "CHARGEBACK",
};

export function mapAsaasPaymentStatus(status: string): FlowChargeStatus | null {
  return Object.hasOwn(ASAAS_STATUS_MAP, status) ? ASAAS_STATUS_MAP[status] : null;
}

export function mapAsaasEventType(eventType: string): FlowPaymentEventType | null {
  return Object.hasOwn(ASAAS_EVENT_MAP, eventType) ? ASAAS_EVENT_MAP[eventType] : null;
}

/**
 * Mesma classificação do SQL `gestor_private.asaas_webhook_category`. Evento autêntico
 * fora do esperado vira REVIEW (fica retido), nunca erro: o Asaas pausa a fila
 * quando o webhook responde erro repetidamente.
 */
export function classifyAsaasEvent(
  eventType: string,
  paymentStatus: string,
): FlowAsaasEventCategory {
  // Baixa em PAYMENT_CONFIRMED ou PAYMENT_RECEIVED, o que chegar primeiro;
  // só com status que o Flow trata como PAID.
  const eventMapped = mapAsaasEventType(eventType);
  if (eventMapped === "PAYMENT_CONFIRMED" || eventMapped === "PAYMENT_SETTLED") {
    return mapAsaasPaymentStatus(paymentStatus) === "PAID" ? "PAYMENT" : "REVIEW";
  }
  if (eventType === "PAYMENT_REFUNDED" || eventType === "PAYMENT_RECEIVED_IN_CASH_UNDONE") {
    return "REVERSAL";
  }
  if (/CHARGEBACK/.test(eventType)) return "CHARGEBACK";
  if (/REFUND/.test(eventType)) return "REVIEW";
  if (eventType === "PAYMENT_OVERDUE") return "OVERDUE";
  if (eventType === "PAYMENT_DELETED") return "CANCELLED";
  if (eventType === "PAYMENT_RESTORED") return "RESTORED";
  return "OBSERVE";
}

/** Normalização pura do corpo do webhook. Lança TypeError em payload inválido. */
export function parseAsaasWebhookPayload(input: unknown): ParsedAsaasWebhook {
  const body = record(input);
  // A conta Asaas pode ser compartilhada (ex.: MobiMedical) e mandar eventos de
  // todas as cobranças. Só externalReference "flow:" segue; o resto é descartado
  // antes de qualquer validação ou leitura de dados pessoais.
  const rawPayment = body.payment;
  const rawReference: unknown =
    rawPayment !== null && typeof rawPayment === "object" && !Array.isArray(rawPayment)
      ? Object.getOwnPropertyDescriptor(rawPayment, "externalReference")?.value
      : undefined;
  if (typeof rawReference !== "string" || !rawReference.startsWith("flow:")) {
    return { kind: "UNROUTED", reason: "not_flow" };
  }
  const reference = parseFlowExternalReference(rawReference);
  if (!reference) return { kind: "UNROUTED", reason: "invalid_flow_reference" };

  const eventId = identifier(body.id);
  const eventType = token(body.event);
  if (!/^PAYMENT_[A-Z0-9_]+$/.test(eventType)) return invalid();
  const payment = record(rawPayment);

  const paymentStatus = token(payment.status);
  return {
    kind: "FLOW",
    event: {
      eventId,
      eventType,
      paymentId: identifier(payment.id),
      paymentStatus,
      billingType: optionalToken(payment.billingType),
      valueCents: parseAsaasCents(payment.value),
      netValueCents: optionalCents(payment.netValue),
      originalValueCents: optionalCents(payment.originalValue),
      externalReference: `flow:${reference.organizationId}:${reference.receivableId}`,
      organizationId: reference.organizationId,
      receivableId: reference.receivableId,
      paymentDate: date(payment.paymentDate ?? payment.confirmedDate ?? payment.clientPaymentDate),
      dueDate: date(payment.dueDate),
      flowEventType: mapAsaasEventType(eventType),
      flowChargeStatus:
        payment.deleted === true ? "CANCELLED" : mapAsaasPaymentStatus(paymentStatus),
      category: classifyAsaasEvent(eventType, paymentStatus),
    },
  };
}

/** Pagamento como a API do Asaas devolve em GET /payments/{id}, já normalizado. */
export type AsaasPaymentSnapshot = {
  id: string;
  status: string;
  billingType: string | null;
  valueCents: number;
  netValueCents: number | null;
  externalReference: string | null;
  dueDate: string | null;
  paymentDate: string | null;
  deleted: boolean;
};

export type AsaasPaymentLookup = { found: true; payment: AsaasPaymentSnapshot } | { found: false };

// Só PAYMENT_CREATED/UPDATED e afins (OBSERVE) não mexem na cobrança e não
// vão para a baixa; todo o resto é conferido na API antes de gravar.
const PAYMENT_CHECK_SKIPPED: ReadonlySet<FlowAsaasEventCategory> = new Set(["OBSERVE"]);

export type AsaasPaymentReconciliation =
  | { ok: true; event: NormalizedFlowAsaasEvent }
  | {
      ok: false;
      reason: "payment_not_found" | "payment_mismatch" | "reference_mismatch" | "state_mismatch";
    };

function apiDate(value: string | null): string | null {
  if (value === null) return null;
  try {
    return date(value.slice(0, 10));
  } catch {
    return null;
  }
}

function apiToken(value: string | null): string | null {
  return value !== null && value.length <= 100 && /^[A-Z][A-Z0-9_]*$/.test(value) ? value : null;
}

/**
 * Confere o evento contra o pagamento lido na API e devolve o evento com os
 * dados da API (status, valor, datas). Pagamento confirmado/recebido que a API
 * não mostra como pago vira REVIEW (fica retido, sem baixa). Estorno,
 * chargeback, exclusão e restauração que a API não confirma são descartados.
 */
export function reconcileWithAsaasPayment(
  event: NormalizedFlowAsaasEvent,
  lookup: AsaasPaymentLookup,
): AsaasPaymentReconciliation {
  if (!lookup.found) {
    // Cobrança removida pode não existir mais na API; exclusão nunca desfaz pagamento.
    return event.category === "CANCELLED"
      ? { ok: true, event }
      : { ok: false, reason: "payment_not_found" };
  }
  const payment = lookup.payment;
  if (payment.id !== event.paymentId) return { ok: false, reason: "payment_mismatch" };
  const reference = parseFlowExternalReference(payment.externalReference);
  if (
    !reference ||
    reference.organizationId !== event.organizationId ||
    reference.receivableId !== event.receivableId
  ) {
    return { ok: false, reason: "reference_mismatch" };
  }
  const status = apiToken(payment.status);
  if (!status || !Number.isSafeInteger(payment.valueCents) || payment.valueCents < 0) {
    return { ok: false, reason: "payment_mismatch" };
  }

  const mapped = mapAsaasPaymentStatus(status);
  const category = classifyAsaasEvent(event.eventType, status);
  let consistent = true;
  if (category === "REVERSAL") {
    consistent = event.eventType === "PAYMENT_REFUNDED" ? mapped === "REFUNDED" : mapped !== "PAID";
  } else if (category === "CHARGEBACK") {
    consistent = mapped === "CHARGEBACK";
  } else if (category === "CANCELLED") {
    consistent = payment.deleted;
  } else if (category === "RESTORED") {
    consistent = !payment.deleted;
  }
  if (!consistent) return { ok: false, reason: "state_mismatch" };

  const netValueCents =
    payment.netValueCents !== null &&
    Number.isSafeInteger(payment.netValueCents) &&
    payment.netValueCents >= 0
      ? payment.netValueCents
      : event.netValueCents;
  return {
    ok: true,
    event: {
      ...event,
      paymentStatus: status,
      billingType: apiToken(payment.billingType) ?? event.billingType,
      valueCents: payment.valueCents,
      netValueCents,
      paymentDate: apiDate(payment.paymentDate) ?? event.paymentDate,
      dueDate: apiDate(payment.dueDate) ?? event.dueDate,
      flowChargeStatus: payment.deleted ? "CANCELLED" : mapped,
      category,
    },
  };
}

function safeCents(value: bigint): number {
  if (value < 0n || value > BigInt(Number.MAX_SAFE_INTEGER)) {
    throw new Error("asaas_payment_invalid");
  }
  return Number(value);
}

/**
 * GET /payments/{id} na conta Asaas da própria organização, com a credencial
 * do Vault (gestor_asaas_api_key:<org>). Sem credencial no Vault, lança (503):
 * nunca a conta Asaas do ambiente, que no projeto da EVA é a da MobiMedical.
 * `found: false` só para 404; qualquer outra falha lança e o Asaas reenvia.
 */
export async function fetchAsaasPayment(
  client: ServiceClientLike,
  organizationId: string,
  paymentId: string,
): Promise<AsaasPaymentLookup> {
  const record = await loadVaultCredentials(client, "ASAAS", organizationId);
  if (!record) throw new Error("asaas_credentials_unavailable");
  const asaas = new AsaasClient({
    apiKey: String(record.apiKey),
    environment:
      String(record.environment ?? "").toUpperCase() === "PRODUCTION" ? "PRODUCTION" : "SANDBOX",
  });
  let payment: Awaited<ReturnType<AsaasClient["getPayment"]>>;
  try {
    payment = await asaas.getPayment(paymentId);
  } catch (error) {
    // Só 404 é resposta; o resto (rede, 401, 429, 5xx) vira 503 e o Asaas reenvia.
    if ((error as { code?: unknown } | null)?.code === "asaas_not_found") return { found: false };
    throw new Error("asaas_payment_check_unavailable");
  }
  return {
    found: true,
    payment: {
      id: payment.id,
      status: payment.status,
      billingType: payment.billingType || null,
      valueCents: safeCents(payment.valueCents),
      netValueCents: payment.netValueCents === null ? null : safeCents(payment.netValueCents),
      externalReference: payment.externalReference,
      dueDate: payment.dueDate || null,
      paymentDate: payment.paymentDate,
      deleted: payment.deleted,
    },
  };
}

export function readAccessToken(request: Request): string | null {
  const header = request.headers.get("asaas-access-token");
  if (!isIdentifier(header) || header.includes(",")) return null;
  return header;
}

/** Adapter de webhook do Asaas sobre o cliente service_role do Supabase. */
export const asaasWebhookAdapter: PaymentWebhookAdapter<NormalizedFlowAsaasEvent> = {
  maxBodyBytes: ASAAS_WEBHOOK_MAX_BODY_BYTES,
  parse(body) {
    const parsed = parseAsaasWebhookPayload(body);
    return parsed.kind === "UNROUTED"
      ? parsed
      : { kind: "ROUTED", organizationId: parsed.event.organizationId, event: parsed.event };
  },
  readCredential: readAccessToken,
  async verify(
    client: ServiceClientLike,
    organizationId: string,
    suppliedToken: string,
  ): Promise<OrganizationTokenVerification> {
    const { data, error } = await client.rpc("asaas_webhook_verify_token", {
      target_organization_id: organizationId,
      supplied_token: suppliedToken,
    });
    if (error) throw new Error("asaas_webhook_token_unavailable");
    if (
      data === "MATCH" ||
      data === "MISMATCH" ||
      data === "TOKEN_REQUIRED" ||
      data === "NOT_CONFIGURED" ||
      data === "UNKNOWN_ORGANIZATION"
    ) {
      return data;
    }
    throw new Error("asaas_webhook_token_unavailable");
  },
  async confirm(client, organizationId, event) {
    if (PAYMENT_CHECK_SKIPPED.has(event.category)) return { ok: true, event };
    const lookup = await fetchAsaasPayment(client, organizationId, event.paymentId);
    return reconcileWithAsaasPayment(event, lookup);
  },
  async receive(client, organizationId, event) {
    const { data, error } = await client.rpc("command_receive_asaas_webhook", {
      input: { organizationId, event },
    });
    if (error || !data || typeof data !== "object" || Array.isArray(data)) {
      throw new Error("asaas_webhook_receipt_failed");
    }
    const receipt = data as Record<string, unknown>;
    if (typeof receipt.duplicate !== "boolean" || typeof receipt.ignored !== "boolean") {
      throw new Error("asaas_webhook_receipt_failed");
    }
    return { duplicate: receipt.duplicate, ignored: receipt.ignored };
  },
};
