import { createHash, timingSafeEqual } from "node:crypto";
import type { ChargeStatus, MoneyCents } from "@yatta/domain";
import type {
  ChargeResult,
  CreateChargeInput,
  ExternalCustomer,
  ExternalRecipient,
  PaymentCustomerInput,
  PaymentMethod,
  PaymentProvider,
  RecipientInput,
  RefundInput,
  RefundResult,
  Settlement,
  VerifiedPaymentEvent,
  WebhookRequest,
} from "./payment-provider.js";

/**
 * Provedor Asaas do EVA Flow para o lado Node (aplicação, mock-api, ferramentas).
 *
 * Espelha o cliente das Edge Functions (`supabase/functions/_shared/asaas-client.ts`):
 * mesmo header `access_token`, `User-Agent`, timeout, busca por `externalReference`
 * antes de criar cobrança, busca por CPF/CNPJ antes de criar cliente, conversão
 * exata centavos <-> reais e erros que nunca carregam a chave.
 */

export type AsaasEnvironment = "SANDBOX" | "PRODUCTION";

export interface AsaasProviderOptions {
  apiKey: string;
  environment: AsaasEnvironment;
  /** Token configurado no webhook do Asaas (header `asaas-access-token`). */
  webhookToken?: string;
  /**
   * Converte o `cpfToken`/`taxIdToken` do Flow no CPF/CNPJ em claro exigido
   * pelo Asaas. Sem ele, só é aceito um token que já seja um CPF/CNPJ válido.
   */
  resolveTaxId?: (token: string) => Promise<string>;
  fetchImpl?: typeof fetch;
  timeoutMs?: number;
  userAgent?: string;
}

export type AsaasProviderErrorCode =
  | "asaas_invalid_input"
  | "asaas_unauthorized"
  | "asaas_request_rejected"
  | "asaas_not_found"
  | "asaas_rate_limited"
  | "asaas_unavailable"
  | "asaas_timeout"
  | "asaas_invalid_response"
  | "asaas_reference_conflict"
  | "asaas_unsupported"
  | "asaas_webhook_unauthorized";

export class AsaasProviderError extends Error {
  override readonly name = "AsaasProviderError";
  constructor(
    readonly code: AsaasProviderErrorCode,
    message: string,
    readonly httpStatus: number | null,
    readonly retryable: boolean,
    readonly providerErrors: readonly { code: string; description: string }[] = [],
  ) {
    super(message);
  }
}

export function asaasBaseUrl(environment: AsaasEnvironment): string {
  if (environment === "SANDBOX") return "https://api-sandbox.asaas.com/v3";
  if (environment === "PRODUCTION") return "https://api.asaas.com/v3";
  throw invalidInput("Ambiente Asaas inválido.");
}

const DEFAULT_TIMEOUT_MS = 15_000;
const DEFAULT_USER_AGENT = "EVA-Flow/asaas-provider";
const MAX_CENTS = 999_999_999_999_999n;
const ASAAS_KEY_PATTERN = /\$?aact_[A-Za-z0-9_$\-.:]+/g;

function invalidInput(message: string): AsaasProviderError {
  return new AsaasProviderError("asaas_invalid_input", message, null, false);
}

function invalidResponse(): AsaasProviderError {
  return new AsaasProviderError(
    "asaas_invalid_response",
    "O Asaas retornou uma resposta inválida.",
    null,
    true,
  );
}

function unsupported(operation: string): AsaasProviderError {
  return new AsaasProviderError(
    "asaas_unsupported",
    `${operation} ainda não é suportado pelo provedor Asaas do Flow.`,
    null,
    false,
  );
}

// ---------------------------------------------------------------------------
// Dinheiro e percentuais (exatos, sem float)
// ---------------------------------------------------------------------------

export function asaasCentsToReais(cents: MoneyCents): number {
  if (typeof cents !== "bigint") throw invalidInput("Valor deve estar em centavos (bigint).");
  if (cents <= 0n) throw invalidInput("Valor deve ser maior que zero.");
  if (cents > MAX_CENTS) throw invalidInput("Valor acima do limite suportado.");
  const value = Number(`${cents / 100n}.${(cents % 100n).toString().padStart(2, "0")}`);
  if (asaasReaisToCents(value) !== cents)
    throw invalidInput("Valor não representável com exatidão.");
  return value;
}

export function asaasReaisToCents(value: unknown): MoneyCents {
  let text: string;
  if (typeof value === "number" && Number.isFinite(value)) text = String(value);
  else if (typeof value === "string") text = value.trim();
  else throw invalidResponse();
  const match = /^(-?)(\d+)(?:\.(\d{1,2}))?$/.exec(text);
  if (!match) throw invalidResponse();
  const cents = BigInt(match[2]) * 100n + BigInt((match[3] ?? "").padEnd(2, "0"));
  return match[1] === "-" ? -cents : cents;
}

export function asaasBasisPointsToPercent(basisPoints: number, field: string): number {
  if (!Number.isSafeInteger(basisPoints) || basisPoints < 0 || basisPoints > 10_000) {
    throw invalidInput(`${field} deve ser inteiro entre 0 e 10000 basis points.`);
  }
  const whole = Math.trunc(basisPoints / 100);
  return Number(`${whole}.${String(basisPoints - whole * 100).padStart(2, "0")}`);
}

export function redactAsaasSecrets(text: string, secrets: readonly string[] = []): string {
  let output = text;
  for (const secret of secrets) {
    if (secret && secret.length >= 4) output = output.split(secret).join("[redacted]");
  }
  return output.replace(ASAAS_KEY_PATTERN, "[redacted]");
}

export function normalizeAsaasCpfCnpj(value: unknown): string {
  if (typeof value !== "string") throw invalidInput("CPF/CNPJ é obrigatório.");
  const normalized = value.replace(/[\s./-]/g, "").toUpperCase();
  if (/^\d{11}$/.test(normalized) || /^[0-9A-Z]{12}\d{2}$/.test(normalized)) return normalized;
  throw invalidInput("CPF/CNPJ inválido.");
}

// ---------------------------------------------------------------------------
// Mapeamento de status e eventos
// ---------------------------------------------------------------------------

const STATUS_MAP: Record<string, ChargeStatus> = {
  PENDING: "PENDING",
  AWAITING_RISK_ANALYSIS: "PENDING",
  // Vencida continua pagável no Asaas; EXPIRED é terminal no Flow.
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

export function mapAsaasPaymentStatus(status: string, deleted = false): ChargeStatus {
  if (deleted) return "CANCELLED";
  const mapped = STATUS_MAP[status];
  if (!mapped) {
    throw new AsaasProviderError(
      "asaas_invalid_response",
      "Status de cobrança do Asaas não reconhecido.",
      null,
      false,
    );
  }
  return mapped;
}

const EVENT_MAP: Record<string, VerifiedPaymentEvent["eventType"]> = {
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

type JsonObject = Record<string, unknown>;

function isObject(value: unknown): value is JsonObject {
  return typeof value === "object" && value !== null && !Array.isArray(value);
}

function optionalString(value: unknown): string | undefined {
  return typeof value === "string" && value.length > 0 ? value : undefined;
}

function requireText(value: unknown, field: string, max = 255): string {
  if (typeof value !== "string" || !value.trim()) throw invalidInput(`${field} é obrigatório.`);
  const text = value.trim();
  if (text.length > max) throw invalidInput(`${field} excede ${max} caracteres.`);
  return text;
}

function requireProviderId(value: unknown, field: string): string {
  if (typeof value !== "string" || !/^[A-Za-z0-9_-]{1,100}$/.test(value)) {
    throw invalidInput(`${field} inválido.`);
  }
  return value;
}

function requireDate(value: unknown): string {
  if (typeof value !== "string" || !/^\d{4}-\d{2}-\d{2}$/.test(value)) {
    throw invalidInput("Vencimento deve estar no formato yyyy-mm-dd.");
  }
  const date = new Date(`${value}T00:00:00Z`);
  if (Number.isNaN(date.getTime()) || date.toISOString().slice(0, 10) !== value) {
    throw invalidInput("Vencimento inválido.");
  }
  return value;
}

function optionalBasisPoints(metadata: Record<string, string>, key: string): number | undefined {
  const raw = metadata[key];
  if (raw === undefined || raw === "") return undefined;
  if (!/^\d+$/.test(raw)) throw invalidInput(`${key} deve ser inteiro.`);
  return Number(raw);
}

function asaasDateToIso(value: unknown): string | undefined {
  if (typeof value !== "string") return undefined;
  // O Asaas envia "yyyy-mm-dd hh:mm:ss" no horário de Brasília.
  const match = /^(\d{4}-\d{2}-\d{2})[ T](\d{2}:\d{2}:\d{2})$/.exec(value);
  if (match) return new Date(`${match[1]}T${match[2]}-03:00`).toISOString();
  return Number.isNaN(Date.parse(value)) ? undefined : new Date(value).toISOString();
}

function scalarText(value: unknown, fallback: string): string {
  return typeof value === "string" || typeof value === "number" ? String(value) : fallback;
}

function sha256(value: string): Buffer {
  return createHash("sha256").update(value, "utf8").digest();
}

// ---------------------------------------------------------------------------
// Provedor
// ---------------------------------------------------------------------------

export class AsaasProvider implements PaymentProvider {
  readonly providerName = "asaas";
  readonly environment: AsaasEnvironment;
  readonly #apiKey: string;
  readonly #webhookToken: string | undefined;
  readonly #baseUrl: string;
  readonly #fetch: typeof fetch;
  readonly #timeoutMs: number;
  readonly #userAgent: string;
  readonly #resolveTaxId: (token: string) => Promise<string>;
  readonly #inFlight = new Map<string, Promise<ChargeResult>>();

  constructor(options: AsaasProviderOptions) {
    if (!options || typeof options.apiKey !== "string" || !options.apiKey.trim()) {
      throw invalidInput("Credencial Asaas indisponível.");
    }
    this.#apiKey = options.apiKey.trim();
    this.#baseUrl = asaasBaseUrl(options.environment);
    this.environment = options.environment;
    this.#webhookToken = options.webhookToken?.trim() || undefined;
    this.#fetch = options.fetchImpl ?? fetch;
    this.#timeoutMs = options.timeoutMs ?? DEFAULT_TIMEOUT_MS;
    this.#userAgent = options.userAgent ?? DEFAULT_USER_AGENT;
    this.#resolveTaxId = options.resolveTaxId ?? (async (token) => token);
  }

  toJSON(): { provider: "asaas"; environment: AsaasEnvironment } {
    return { provider: "asaas", environment: this.environment };
  }

  async createCustomer(input: PaymentCustomerInput): Promise<ExternalCustomer> {
    const cpfCnpj = normalizeAsaasCpfCnpj(await this.#resolveTaxId(input.cpfToken));
    const name = requireText(input.name, "Nome do cliente", 200);
    const externalReference = requireText(
      input.metadata.externalReference ?? input.internalCustomerId,
      "externalReference",
    );

    const existing = this.#list(
      await this.#request("GET", `/customers?cpfCnpj=${encodeURIComponent(cpfCnpj)}`),
    ).find((item) => typeof item.id === "string" && item.deleted !== true);
    if (existing) return { externalId: existing.id as string, status: "ACTIVE" };

    const body: JsonObject = { name, cpfCnpj, externalReference, notificationDisabled: true };
    if (input.email?.trim()) body.email = input.email.trim();
    if (input.phone?.trim()) body.mobilePhone = input.phone.replace(/\D/g, "");
    const created = await this.#request("POST", "/customers", body);
    if (!isObject(created) || typeof created.id !== "string") throw invalidResponse();
    return { externalId: created.id, status: "ACTIVE" };
  }

  async createRecipient(_input: RecipientInput): Promise<ExternalRecipient> {
    throw unsupported("Cadastro de recebedor (subconta)");
  }

  createCharge(input: CreateChargeInput): Promise<ChargeResult> {
    let key: string;
    try {
      key = requireText(input.idempotencyKey, "idempotencyKey");
    } catch (error) {
      return Promise.reject(error instanceof Error ? error : new Error(String(error)));
    }
    const running = this.#inFlight.get(key);
    if (running) return running;
    const promise = this.#createCharge(input).finally(() => this.#inFlight.delete(key));
    this.#inFlight.set(key, promise);
    return promise;
  }

  async #createCharge(input: CreateChargeInput): Promise<ChargeResult> {
    if (input.method !== "PIX" && input.method !== "BOLETO") {
      throw invalidInput("Forma de pagamento inválida.");
    }
    if (input.allocations.length > 0) {
      const allocated = input.allocations.reduce((sum, item) => sum + item.amountCents, 0n);
      if (allocated !== input.amountCents) {
        throw invalidInput("A divisão da cobrança não fecha com o valor total.");
      }
    }
    const metadata = input.metadata ?? {};
    const externalReference = requireText(
      metadata.externalReference ?? input.idempotencyKey,
      "externalReference",
    );
    const body: JsonObject = {
      customer: requireProviderId(input.externalCustomerId, "Cliente Asaas"),
      billingType: input.method,
      value: asaasCentsToReais(input.amountCents),
      dueDate: requireDate(input.dueDate),
      description: requireText(
        input.description ?? `Cobrança ${externalReference}`,
        "Descrição",
        500,
      ),
      externalReference,
    };
    const fine = optionalBasisPoints(metadata, "lateFeeBasisPoints");
    if (fine) body.fine = { value: asaasBasisPointsToPercent(fine, "Multa"), type: "PERCENTAGE" };
    const interest = optionalBasisPoints(metadata, "lateInterestMonthlyBasisPoints");
    if (interest) body.interest = { value: asaasBasisPointsToPercent(interest, "Juros de mora") };
    const discount = optionalBasisPoints(metadata, "earlyPaymentDiscountBasisPoints");
    if (discount) {
      const days = optionalBasisPoints(metadata, "discountDueDateLimitDays") ?? 0;
      if (days > 365) throw invalidInput("Prazo do desconto deve ser até 365 dias.");
      body.discount = {
        value: asaasBasisPointsToPercent(discount, "Desconto"),
        dueDateLimitDays: days,
        type: "PERCENTAGE",
      };
    }

    const existing = this.#list(
      await this.#request(
        "GET",
        `/payments?externalReference=${encodeURIComponent(externalReference)}`,
      ),
    ).filter((item) => item.externalReference === externalReference && item.deleted !== true);

    let payment: JsonObject;
    if (existing.length > 0) {
      payment = existing[0]!;
      if (asaasReaisToCents(payment.value) !== input.amountCents) {
        throw new AsaasProviderError(
          "asaas_reference_conflict",
          "Já existe cobrança no Asaas com esta referência e valor diferente.",
          null,
          false,
        );
      }
    } else {
      const created = await this.#request("POST", "/payments", body);
      if (!isObject(created)) throw invalidResponse();
      payment = created;
    }

    const result = this.#toCharge(payment, input.method);
    if (result.status === "PENDING") {
      if (input.method === "PIX") {
        const pix = await this.#request("GET", `/payments/${result.externalId}/pixQrCode`);
        if (!isObject(pix) || typeof pix.payload !== "string" || !pix.payload) {
          throw invalidResponse();
        }
        result.pixCopyPaste = pix.payload;
      } else {
        const boleto = await this.#request(
          "GET",
          `/payments/${result.externalId}/identificationField`,
        );
        if (
          !isObject(boleto) ||
          typeof boleto.identificationField !== "string" ||
          !boleto.identificationField
        ) {
          throw invalidResponse();
        }
        // Linha digitável: o que o pagador copia no app do banco.
        result.boletoBarcode = boleto.identificationField;
        if (typeof boleto.barCode === "string") result.raw.barCode = boleto.barCode;
      }
    }
    return result;
  }

  async getCharge(externalId: string): Promise<ChargeResult> {
    const id = requireProviderId(externalId, "Id da cobrança");
    const payment = await this.#request("GET", `/payments/${id}`);
    if (!isObject(payment)) throw invalidResponse();
    return this.#toCharge(payment);
  }

  async cancelCharge(externalId: string, _idempotencyKey: string): Promise<ChargeResult> {
    const current = await this.getCharge(externalId);
    if (current.status === "CANCELLED") return current;
    if (current.status !== "PENDING") {
      throw new AsaasProviderError(
        "asaas_request_rejected",
        "Só cobranças pendentes podem ser canceladas.",
        null,
        false,
      );
    }
    const removed = await this.#request("DELETE", `/payments/${current.externalId}`);
    if (!isObject(removed) || removed.deleted !== true) throw invalidResponse();
    return { ...current, status: "CANCELLED", raw: { ...current.raw, deleted: true } };
  }

  async refundCharge(input: RefundInput): Promise<RefundResult> {
    const id = requireProviderId(input.externalChargeId, "Id da cobrança");
    const value = asaasCentsToReais(input.amountCents);
    const payment = await this.#request("POST", `/payments/${id}/refund`, {
      value,
      description: requireText(input.reason, "Motivo do estorno", 500),
    });
    if (!isObject(payment) || typeof payment.status !== "string") throw invalidResponse();
    return {
      externalId: id,
      status: payment.status === "REFUNDED" ? "COMPLETED" : "PENDING",
      amountCents: input.amountCents,
      raw: { id, status: payment.status },
    };
  }

  async getSettlements(_input: {
    from: string;
    to: string;
    cursor?: string;
  }): Promise<{ items: Settlement[]; nextCursor?: string }> {
    throw unsupported("Consulta de repasses");
  }

  async verifyWebhook(request: WebhookRequest): Promise<VerifiedPaymentEvent> {
    const unauthorized = () =>
      new AsaasProviderError(
        "asaas_webhook_unauthorized",
        "Webhook Asaas não autenticado.",
        null,
        false,
      );
    if (!this.#webhookToken) throw unauthorized();
    const supplied =
      request.headers["asaas-access-token"] ??
      Object.entries(request.headers).find(
        ([name]) => name.toLowerCase() === "asaas-access-token",
      )?.[1];
    if (typeof supplied !== "string" || !supplied) throw unauthorized();
    if (!timingSafeEqual(sha256(supplied), sha256(this.#webhookToken))) throw unauthorized();

    let payload: unknown;
    try {
      payload = JSON.parse(new TextDecoder().decode(request.rawBody)) as unknown;
    } catch {
      throw invalidResponse();
    }
    if (!isObject(payload) || typeof payload.event !== "string" || !isObject(payload.payment)) {
      throw invalidResponse();
    }
    const payment = payload.payment;
    const eventType = EVENT_MAP[payload.event];
    if (!eventType || typeof payment.id !== "string") {
      throw new AsaasProviderError(
        "asaas_invalid_response",
        "Evento Asaas não suportado.",
        null,
        false,
      );
    }
    const eventId =
      typeof payload.id === "string" && payload.id
        ? payload.id
        : `${payload.event}:${payment.id}:${scalarText(payload.dateCreated, "")}`;
    const occurredAt =
      asaasDateToIso(payload.dateCreated) ??
      asaasDateToIso(payment.paymentDate) ??
      new Date().toISOString();

    const event: VerifiedPaymentEvent = {
      eventId,
      eventType,
      occurredAt,
      externalChargeId: payment.id,
      payload,
    };
    if (typeof payment.customer === "string") event.externalCustomerId = payment.customer;
    if (payment.value !== undefined) event.amountCents = asaasReaisToCents(payment.value);
    return event;
  }

  #toCharge(payment: JsonObject, method?: PaymentMethod): ChargeResult {
    if (
      typeof payment.id !== "string" ||
      typeof payment.status !== "string" ||
      typeof payment.dueDate !== "string"
    ) {
      throw invalidResponse();
    }
    const billingType = payment.billingType;
    const resolvedMethod: PaymentMethod = method ?? (billingType === "BOLETO" ? "BOLETO" : "PIX");
    const amountCents = asaasReaisToCents(payment.value);
    const invoiceUrl = optionalString(payment.invoiceUrl) ?? "";
    return {
      externalId: payment.id,
      status: mapAsaasPaymentStatus(payment.status, payment.deleted === true),
      amountCents,
      method: resolvedMethod,
      dueDate: payment.dueDate,
      paymentUrl: invoiceUrl,
      raw: {
        id: payment.id,
        status: payment.status,
        billingType: typeof billingType === "string" ? billingType : null,
        valueCents: amountCents.toString(),
        dueDate: payment.dueDate,
        externalReference: optionalString(payment.externalReference) ?? null,
        invoiceUrl: invoiceUrl || null,
        bankSlipUrl: optionalString(payment.bankSlipUrl) ?? null,
        deleted: payment.deleted === true,
      },
    };
  }

  #list(value: unknown): JsonObject[] {
    if (!isObject(value) || !Array.isArray(value.data)) throw invalidResponse();
    return value.data.filter(isObject);
  }

  async #request(
    method: "GET" | "POST" | "DELETE",
    path: string,
    body?: JsonObject,
  ): Promise<unknown> {
    const headers: Record<string, string> = {
      accept: "application/json",
      "user-agent": this.#userAgent,
      access_token: this.#apiKey,
    };
    if (body !== undefined) headers["content-type"] = "application/json";

    let response: Response;
    try {
      response = await this.#fetch(`${this.#baseUrl}${path}`, {
        method,
        headers,
        redirect: "error",
        signal: AbortSignal.timeout(this.#timeoutMs),
        ...(body !== undefined ? { body: JSON.stringify(body) } : {}),
      });
    } catch (error) {
      const timeout =
        error instanceof Error && (error.name === "TimeoutError" || error.name === "AbortError");
      throw timeout
        ? new AsaasProviderError("asaas_timeout", "O Asaas não respondeu a tempo.", null, true)
        : new AsaasProviderError(
            "asaas_unavailable",
            "O Asaas está indisponível no momento.",
            null,
            true,
          );
    }

    if (!response.ok) throw await this.#httpError(response);
    try {
      return (await response.json()) as unknown;
    } catch {
      throw invalidResponse();
    }
  }

  async #httpError(response: Response): Promise<AsaasProviderError> {
    const status = response.status;
    let providerErrors: { code: string; description: string }[] = [];
    try {
      const payload = (await response.json()) as unknown;
      if (isObject(payload) && Array.isArray(payload.errors)) {
        providerErrors = payload.errors
          .filter(isObject)
          .slice(0, 10)
          .map((item) => ({
            code: redactAsaasSecrets(scalarText(item.code, "unknown"), [this.#apiKey]).slice(
              0,
              100,
            ),
            description: redactAsaasSecrets(scalarText(item.description, ""), [this.#apiKey]).slice(
              0,
              300,
            ),
          }));
      }
    } catch {
      // Corpo não JSON: segue só com o status.
    }
    const fail = (code: AsaasProviderErrorCode, message: string, retryable: boolean) =>
      new AsaasProviderError(code, message, status, retryable, providerErrors);
    if (status === 401 || status === 403) {
      return fail("asaas_unauthorized", `O Asaas recusou a credencial (${status}).`, false);
    }
    if (status === 404) return fail("asaas_not_found", "Recurso não encontrado no Asaas.", false);
    if (status === 429) return fail("asaas_rate_limited", "Limite de requisições do Asaas.", true);
    if (status >= 500) {
      return fail("asaas_unavailable", `O Asaas está indisponível no momento (${status}).`, true);
    }
    return fail("asaas_request_rejected", `O Asaas recusou a requisição (${status}).`, false);
  }
}
