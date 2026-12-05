// Webhook do Asaas no EVA Flow. Segue o modelo da EVA principal
// (supabase/functions/_shared/asaas-webhook-*.ts na raiz do repositório):
// header `asaas-access-token` comparado em tempo constante, inbox idempotente
// pelo id do evento e baixa assíncrona no integration-worker.
//
// A organização vem do externalReference `flow:<organization_id>:<receivable_id>`
// (contrato em docs/28_FLOW_CELOMAR_CONTRATOS.md). Nenhum token ou chave é
// registrado em log, devolvido em resposta ou gravado no inbox.
//
// O corpo do webhook não é a fonte da verdade: antes de gravar o evento (e,
// portanto, antes da baixa no integration-worker), o pagamento é lido por GET
// na API do Asaas com a conta da organização, e o status e o valor gravados
// são os da API.

import { corsHeaders, jsonResponse } from "./http.ts";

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

/**
 * MATCH/MISMATCH: a organização tem token próprio no Vault.
 * TOKEN_REQUIRED: a organização tem conta Asaas própria (chave no Vault) mas
 * nenhum token de webhook cadastrado; o token geral do projeto não vale.
 * NOT_CONFIGURED: sem conta própria; usa a conta e o token geral do projeto.
 */
export type OrganizationTokenVerification =
  "MATCH" | "MISMATCH" | "TOKEN_REQUIRED" | "NOT_CONFIGURED" | "UNKNOWN_ORGANIZATION";

export type AsaasWebhookAuthentication =
  "AUTHENTICATED" | "UNAUTHENTICATED" | "UNAVAILABLE" | "UNKNOWN_ORGANIZATION";

export type AsaasWebhookReceipt = { duplicate: boolean; ignored: boolean };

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

export type AsaasWebhookDependencies = {
  /** Compara o token no banco contra app.asaas_credentials_for(org).webhookToken. */
  verifyOrganizationToken: (
    organizationId: string,
    suppliedToken: string,
  ) => Promise<OrganizationTokenVerification>;
  /** Token geral do projeto (ASAAS_WEBHOOK_TOKEN), só para quem não tem conta própria. */
  fallbackToken: () => string | undefined;
  /**
   * GET /payments/{id} na conta Asaas da organização. `found: false` só para
   * 404; qualquer outra falha lança (o webhook responde 503 e o Asaas reenvia).
   */
  fetchPayment: (organizationId: string, paymentId: string) => Promise<AsaasPaymentLookup>;
  receive: (
    organizationId: string,
    event: NormalizedFlowAsaasEvent,
  ) => Promise<AsaasWebhookReceipt>;
};

export const ASAAS_WEBHOOK_MAX_BODY_BYTES = 256_000;

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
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
 * Mesma classificação do SQL `app.asaas_webhook_category`. Evento autêntico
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

async function sha256(value: string): Promise<Uint8Array> {
  return new Uint8Array(await crypto.subtle.digest("SHA-256", new TextEncoder().encode(value)));
}

/** Compara dois segredos em tempo constante (digests de mesmo tamanho). */
export async function constantTimeTokenEquals(
  supplied: string,
  expected: string,
): Promise<boolean> {
  const [left, right] = await Promise.all([sha256(supplied), sha256(expected)]);
  let difference = left.length ^ right.length;
  for (let index = 0; index < left.length; index += 1) {
    difference |= left[index] ^ (right[index] ?? 0);
  }
  return difference === 0;
}

export function readAccessToken(request: Request): string | null {
  const header = request.headers.get("asaas-access-token");
  if (!isIdentifier(header) || header.includes(",")) return null;
  return header;
}

/**
 * Token da organização (Vault, via SQL) quando cadastrado. Organização com
 * conta Asaas própria exige o próprio token. Só quem usa a conta geral do
 * projeto aceita a variável ASAAS_WEBHOOK_TOKEN. Sem organização, só o
 * fallback autentica.
 */
export async function authenticateAsaasWebhook(input: {
  suppliedToken: string | null;
  organizationId: string | null;
  verifyOrganizationToken: AsaasWebhookDependencies["verifyOrganizationToken"];
  fallbackToken: string | undefined;
}): Promise<AsaasWebhookAuthentication> {
  if (!input.suppliedToken) return "UNAUTHENTICATED";
  if (input.organizationId !== null) {
    if (!UUID.test(input.organizationId)) return "UNAUTHENTICATED";
    const verification = await input.verifyOrganizationToken(
      input.organizationId,
      input.suppliedToken,
    );
    if (verification === "UNKNOWN_ORGANIZATION") return "UNKNOWN_ORGANIZATION";
    if (verification === "MATCH") return "AUTHENTICATED";
    if (verification === "MISMATCH") return "UNAUTHENTICATED";
    // Conta própria sem token cadastrado: o token geral não vale para ela.
    if (verification !== "NOT_CONFIGURED") return "UNAVAILABLE";
  }
  const fallback = input.fallbackToken;
  if (!isIdentifier(fallback)) return "UNAVAILABLE";
  return (await constantTimeTokenEquals(input.suppliedToken, fallback))
    ? "AUTHENTICATED"
    : "UNAUTHENTICATED";
}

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

async function readBody(request: Request): Promise<unknown> {
  const length = request.headers.get("content-length");
  if (length !== null && (!/^\d+$/.test(length) || Number(length) > ASAAS_WEBHOOK_MAX_BODY_BYTES)) {
    throw new RangeError("body_limit");
  }
  if (!request.body) throw new SyntaxError("invalid_json");
  const reader = request.body.getReader();
  const chunks: Uint8Array[] = [];
  let size = 0;
  try {
    while (true) {
      const { value, done } = await reader.read();
      if (done) break;
      size += value.byteLength;
      if (size > ASAAS_WEBHOOK_MAX_BODY_BYTES) {
        await reader.cancel().catch(() => {});
        throw new RangeError("body_limit");
      }
      chunks.push(value);
    }
  } finally {
    reader.releaseLock();
  }
  const bytes = new Uint8Array(size);
  let offset = 0;
  for (const chunk of chunks) {
    bytes.set(chunk, offset);
    offset += chunk.byteLength;
  }
  return JSON.parse(new TextDecoder("utf-8", { fatal: true }).decode(bytes));
}

const noStore = { "cache-control": "no-store" };
let unroutedEvents = 0;

/** Handler HTTP: autentica, grava no inbox e responde 200 rápido. A baixa é assíncrona. */
export function createAsaasWebhookHandler(dependencies: AsaasWebhookDependencies) {
  return async (request: Request): Promise<Response> => {
    if (request.method === "OPTIONS") {
      return new Response(null, { status: 204, headers: { ...corsHeaders, ...noStore } });
    }
    if (request.method !== "POST") {
      return jsonResponse({ error: "method_not_allowed" }, 405, noStore);
    }
    let parsed: ParsedAsaasWebhook;
    try {
      parsed = parseAsaasWebhookPayload(await readBody(request));
    } catch (error) {
      return error instanceof RangeError
        ? jsonResponse({ error: "webhook_body_too_large" }, 413, noStore)
        : jsonResponse({ error: "invalid_webhook_payload" }, 400, noStore);
    }

    // Fora do Flow: 200 sem autenticar contra organização, sem gravar e sem
    // processar. Só um contador mínimo no log, sem PII nem ids.
    if (parsed.kind === "UNROUTED") {
      unroutedEvents += 1;
      console.info(`asaas_webhook_unrouted reason=${parsed.reason} count=${unroutedEvents}`);
      return jsonResponse({ accepted: true, duplicate: false, ignored: true }, 200, noStore);
    }

    const suppliedToken = readAccessToken(request);
    if (!suppliedToken) return jsonResponse({ error: "invalid_webhook_auth" }, 401, noStore);

    let authentication: AsaasWebhookAuthentication;
    try {
      authentication = await authenticateAsaasWebhook({
        suppliedToken,
        organizationId: parsed.event.organizationId,
        verifyOrganizationToken: dependencies.verifyOrganizationToken,
        fallbackToken: dependencies.fallbackToken(),
      });
    } catch {
      authentication = "UNAVAILABLE";
    }
    if (authentication === "UNAVAILABLE") {
      return jsonResponse({ error: "webhook_auth_unavailable" }, 503, noStore);
    }
    if (authentication === "UNAUTHENTICATED") {
      return jsonResponse({ error: "invalid_webhook_auth" }, 401, noStore);
    }
    // Organização da referência não existe: nada é gravado.
    if (authentication === "UNKNOWN_ORGANIZATION") {
      console.info("asaas_webhook_unknown_organization");
      return jsonResponse({ accepted: true, duplicate: false, ignored: true }, 200, noStore);
    }

    // Confere o pagamento na API do Asaas antes de gravar (e de qualquer baixa).
    let event = parsed.event;
    if (!PAYMENT_CHECK_SKIPPED.has(event.category)) {
      let lookup: AsaasPaymentLookup;
      try {
        lookup = await dependencies.fetchPayment(event.organizationId, event.paymentId);
      } catch {
        return jsonResponse({ error: "asaas_payment_check_unavailable" }, 503, noStore);
      }
      const reconciled = reconcileWithAsaasPayment(event, lookup);
      if (!reconciled.ok) {
        // A API não confirma o evento: nada é gravado. Log sem ids nem PII.
        console.info(`asaas_webhook_unconfirmed reason=${reconciled.reason}`);
        return jsonResponse({ accepted: true, duplicate: false, ignored: true }, 200, noStore);
      }
      event = reconciled.event;
    }

    try {
      const receipt = await dependencies.receive(event.organizationId, event);
      return jsonResponse(
        { accepted: true, duplicate: receipt.duplicate, ignored: receipt.ignored },
        200,
        noStore,
      );
    } catch {
      return jsonResponse({ error: "webhook_receipt_unavailable" }, 503, noStore);
    }
  };
}

type RpcClient = {
  rpc(
    name: string,
    parameters: Record<string, unknown>,
  ): PromiseLike<{ data: unknown; error: unknown }>;
};

export type AsaasWebhookCredentials = {
  apiKey: string;
  environment: "SANDBOX" | "PRODUCTION";
};

/** Forma mínima do AsaasClient (_shared/asaas-client.ts) usada pelo webhook. */
export type AsaasPaymentReader = {
  getPayment(id: string): Promise<{
    id: string;
    status: string;
    billingType: string;
    valueCents: bigint;
    netValueCents: bigint | null;
    externalReference: string | null;
    dueDate: string;
    paymentDate: string | null;
    deleted: boolean;
  }>;
};

function safeCents(value: bigint): number {
  if (value < 0n || value > BigInt(Number.MAX_SAFE_INTEGER)) {
    throw new Error("asaas_payment_invalid");
  }
  return Number(value);
}

/**
 * Credencial da conta Asaas da organização: chave própria do Vault
 * (asaas_credentials_for) ou, sem ela, a conta geral do projeto
 * (ASAAS_API_KEY/ASAAS_ENVIRONMENT), a mesma regra de resolvePaymentGateway.
 * Nunca vai para log nem resposta.
 */
async function webhookCredentials(
  client: RpcClient,
  env: { get(name: string): string | undefined },
  organizationId: string,
): Promise<AsaasWebhookCredentials> {
  const { data, error } = await client.rpc("asaas_credentials_for", {
    target_organization_id: organizationId,
  });
  if (error) throw new Error("asaas_credentials_unavailable");
  const credentials =
    data && typeof data === "object" && !Array.isArray(data)
      ? (data as Record<string, unknown>)
      : null;
  const environment = (value: unknown): AsaasWebhookCredentials["environment"] =>
    String(value ?? "").toUpperCase() === "PRODUCTION" ? "PRODUCTION" : "SANDBOX";
  if (credentials && typeof credentials.apiKey === "string" && credentials.apiKey) {
    return { apiKey: credentials.apiKey, environment: environment(credentials.environment) };
  }
  const projectKey = env.get("ASAAS_API_KEY") ?? "";
  if (projectKey)
    return { apiKey: projectKey, environment: environment(env.get("ASAAS_ENVIRONMENT")) };
  throw new Error("asaas_credentials_unavailable");
}

/** Dependências reais sobre o cliente service_role do Supabase. */
export function supabaseAsaasWebhookDependencies(
  client: RpcClient,
  env: { get(name: string): string | undefined },
  options: { asaasClient: (credentials: AsaasWebhookCredentials) => AsaasPaymentReader },
): AsaasWebhookDependencies {
  return {
    async verifyOrganizationToken(organizationId, suppliedToken) {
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
    fallbackToken: () => env.get("ASAAS_WEBHOOK_TOKEN"),
    async fetchPayment(organizationId, paymentId) {
      const credentials = await webhookCredentials(client, env, organizationId);
      let payment: Awaited<ReturnType<AsaasPaymentReader["getPayment"]>>;
      try {
        payment = await options.asaasClient(credentials).getPayment(paymentId);
      } catch (error) {
        // Só 404 é resposta; o resto (rede, 401, 429, 5xx) vira 503 e o Asaas reenvia.
        if ((error as { code?: unknown } | null)?.code === "asaas_not_found")
          return { found: false };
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
    },
    async receive(organizationId, event) {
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
}
