/**
 * Cliente Asaas do EVA Flow para Edge Functions (Deno, só `fetch`).
 *
 * Contrato: docs/28_FLOW_CELOMAR_CONTRATOS.md, seção 1 ("Cliente Asaas para
 * Edge Functions"). Segue os padrões da integração Asaas da EVA principal:
 * header `access_token`, `User-Agent` próprio, timeout, `redirect: "error"`,
 * erros sem a chave e redação de segredos em qualquer texto devolvido.
 *
 * Valores monetários entram e saem em centavos (`bigint`). A conversão para
 * reais acontece só aqui dentro e é feita por aritmética inteira e texto
 * decimal, nunca por multiplicação ou divisão em ponto flutuante.
 */

import { asaasCustomerList, selectAsaasCustomer } from "../asaas-customer.ts";

export type AsaasEnvironment = "SANDBOX" | "PRODUCTION";

export interface AsaasCredentials {
  apiKey: string;
  environment: AsaasEnvironment;
  webhookToken?: string;
}

export type AsaasBillingType = "PIX" | "BOLETO" | "UNDEFINED";

export interface AsaasPayment {
  id: string;
  customer: string;
  status: string;
  billingType: string;
  valueCents: bigint;
  netValueCents: bigint | null;
  dueDate: string;
  description: string | null;
  externalReference: string | null;
  invoiceUrl: string | null;
  bankSlipUrl: string | null;
  paymentDate: string | null;
  deleted: boolean;
}

export interface AsaasCustomerInput {
  name: string;
  cpfCnpj: string;
  email?: string;
  mobilePhone?: string;
  externalReference: string;
  /**
   * Cliente já existente no Asaas (achado pelo CPF/CNPJ) com avisos do Asaas
   * ligados passa a ter `notificationDisabled: true`. Usado pela cobrança da
   * família (mensagens saem pela EVA). Sem o campo, o cliente existente não é
   * alterado (comportamento de antes, usado pelo Celomar).
   */
  ensureNotificationDisabled?: boolean;
  /**
   * Cobrança SaaS da Yatta: quem avisa o pagador é o Asaas. Cria o cliente com
   * notificação ligada e religa em cliente já existente na conta.
   */
  enableNotifications?: boolean;
}

export interface AsaasCreatePaymentInput {
  customer: string;
  billingType: AsaasBillingType;
  /** Valor em centavos; convertido para reais só dentro do cliente. */
  valueCents: bigint;
  /** yyyy-mm-dd */
  dueDate: string;
  description: string;
  /** Convenção: `flow:<organization_id>:<receivable_installment_id>`. */
  externalReference: string;
  /** Multa por atraso em basis points -> `fine.value` (%). 200 = 2%. */
  fineBasisPoints?: number;
  /** Juros de mora ao mês em basis points -> `interest.value` (% a.m.). 100 = 1% a.m. */
  interestMonthlyBasisPoints?: number;
  /** Desconto em basis points -> `discount.value` (%). */
  discountBasisPoints?: number;
  /** Dias antes do vencimento até quando o desconto vale. 0 = até o vencimento. */
  discountDueDateLimitDays?: number;
  /**
   * Chave de idempotência do chamador. O Asaas não tem idempotência nativa
   * documentada; a proteção real é a busca por `externalReference` antes de
   * criar. A chave também agrupa chamadas concorrentes no mesmo cliente.
   */
  idempotencyKey: string;
}

export interface AsaasWebhookInput {
  name: string;
  url: string;
  /** E-mail que o Asaas avisa quando a fila do webhook trava. */
  email: string;
  authToken: string;
  events: readonly string[];
}

export interface AsaasClientOptions {
  /** Timeout por requisição. Padrão 15 s. */
  timeoutMs?: number;
  /** User-Agent enviado ao Asaas. */
  userAgent?: string;
}

export type AsaasErrorCode =
  | "asaas_invalid_input"
  | "asaas_unauthorized"
  | "asaas_request_rejected"
  | "asaas_not_found"
  | "asaas_rate_limited"
  | "asaas_unavailable"
  | "asaas_timeout"
  | "asaas_invalid_response"
  | "asaas_reference_conflict";

export interface AsaasProviderError {
  code: string;
  description: string;
}

/** Erro do cliente Asaas. Nunca carrega a chave de API. */
export class AsaasError extends Error {
  override readonly name = "AsaasError";
  constructor(
    readonly code: AsaasErrorCode,
    message: string,
    /** Status HTTP do Asaas; `null` quando não houve resposta. */
    readonly httpStatus: number | null,
    /** Indica se repetir a mesma operação mais tarde pode dar certo. */
    readonly retryable: boolean,
    /** Erros devolvidos pelo Asaas, já com segredos redigidos. */
    readonly providerErrors: readonly AsaasProviderError[] = [],
  ) {
    super(message);
  }
}

const BASE_URLS: Record<AsaasEnvironment, string> = {
  SANDBOX: "https://api-sandbox.asaas.com/v3",
  PRODUCTION: "https://api.asaas.com/v3",
};

export function asaasBaseUrl(environment: AsaasEnvironment): string {
  const url = BASE_URLS[environment];
  if (!url) throw invalidInput("Ambiente Asaas inválido.");
  return url;
}

const DEFAULT_TIMEOUT_MS = 15_000;
const DEFAULT_USER_AGENT = "EVA-Flow/asaas-client";
/** 15 dígitos significativos: limite em que `Number(texto)` volta ao mesmo texto. */
const MAX_CENTS = 999_999_999_999_999n;
const ASAAS_KEY_PATTERN = /\$?aact_[A-Za-z0-9_$\-.:]+/g;
const REDACTED = "[redacted]";

function invalidInput(message: string): AsaasError {
  return new AsaasError("asaas_invalid_input", message, null, false);
}

// ---------------------------------------------------------------------------
// Dinheiro e percentuais (exatos, sem float)
// ---------------------------------------------------------------------------

/** Centavos -> reais como número JSON exato (ex.: 123456n -> 1234.56). */
export function centsToReais(cents: bigint): number {
  if (typeof cents !== "bigint") throw invalidInput("Valor deve estar em centavos (bigint).");
  if (cents <= 0n) throw invalidInput("Valor da cobrança deve ser maior que zero.");
  if (cents > MAX_CENTS) throw invalidInput("Valor da cobrança acima do limite suportado.");
  const text = `${cents / 100n}.${(cents % 100n).toString().padStart(2, "0")}`;
  const value = Number(text);
  // Garante que a serialização JSON do número reproduz exatamente os centavos.
  if (reaisToCents(value) !== cents) throw invalidInput("Valor não representável com exatidão.");
  return value;
}

/** Reais (número ou texto do Asaas) -> centavos, sem float. Rejeita mais de 2 casas. */
export function reaisToCents(value: unknown): bigint {
  let text: string;
  if (typeof value === "number") {
    if (!Number.isFinite(value)) throw invalidResponse();
    text = String(value);
  } else if (typeof value === "string") {
    text = value.trim();
  } else {
    throw invalidResponse();
  }
  const match = /^(-?)(\d+)(?:\.(\d{1,2}))?$/.exec(text);
  if (!match) throw invalidResponse();
  const cents = BigInt(match[2]!) * 100n + BigInt((match[3] ?? "").padEnd(2, "0"));
  return match[1] === "-" ? -cents : cents;
}

/** Basis points -> percentual exato (ex.: 199 -> 1.99, 5 -> 0.05). */
export function basisPointsToPercent(basisPoints: number, field: string): number {
  if (!Number.isSafeInteger(basisPoints) || basisPoints < 0 || basisPoints > 10_000) {
    throw invalidInput(`${field} deve ser inteiro entre 0 e 10000 basis points.`);
  }
  const whole = Math.trunc(basisPoints / 100);
  const fraction = basisPoints - whole * 100;
  return Number(`${whole}.${String(fraction).padStart(2, "0")}`);
}

// ---------------------------------------------------------------------------
// Redação de segredos
// ---------------------------------------------------------------------------

/** Remove a chave informada e qualquer texto com formato de chave Asaas. */
export function redactAsaasSecrets(text: string, secrets: readonly string[] = []): string {
  let output = text;
  for (const secret of secrets) {
    if (secret && secret.length >= 4) output = output.split(secret).join(REDACTED);
  }
  return output.replace(ASAAS_KEY_PATTERN, REDACTED);
}

// ---------------------------------------------------------------------------
// Validação e leitura de respostas
// ---------------------------------------------------------------------------

function invalidResponse(): AsaasError {
  return new AsaasError(
    "asaas_invalid_response",
    "O Asaas retornou uma resposta inválida.",
    null,
    true,
  );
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

/** CPF (11 dígitos) ou CNPJ (14, incluindo o alfanumérico), sem formatação. */
export function normalizeCpfCnpj(value: unknown): string {
  if (typeof value !== "string") throw invalidInput("CPF/CNPJ é obrigatório.");
  const normalized = value.replace(/[\s./-]/g, "").toUpperCase();
  if (/^\d{11}$/.test(normalized) || /^[0-9A-Z]{12}\d{2}$/.test(normalized)) return normalized;
  throw invalidInput("CPF/CNPJ inválido.");
}

type JsonObject = Record<string, unknown>;

function isObject(value: unknown): value is JsonObject {
  return typeof value === "object" && value !== null && !Array.isArray(value);
}

function optionalString(value: unknown): string | null {
  return typeof value === "string" && value.length > 0 ? value : null;
}

function listData(value: unknown): JsonObject[] {
  if (!isObject(value) || !Array.isArray(value.data)) throw invalidResponse();
  return value.data.filter(isObject);
}

export function parseAsaasPayment(value: unknown): AsaasPayment {
  if (!isObject(value)) throw invalidResponse();
  const { id, customer, status, billingType, dueDate } = value;
  if (
    typeof id !== "string" ||
    typeof customer !== "string" ||
    typeof status !== "string" ||
    typeof billingType !== "string" ||
    typeof dueDate !== "string"
  ) {
    throw invalidResponse();
  }
  return {
    id,
    customer,
    status,
    billingType,
    valueCents: reaisToCents(value.value),
    netValueCents:
      value.netValue === undefined || value.netValue === null ? null : reaisToCents(value.netValue),
    dueDate,
    description: optionalString(value.description),
    externalReference: optionalString(value.externalReference),
    invoiceUrl: optionalString(value.invoiceUrl),
    bankSlipUrl: optionalString(value.bankSlipUrl),
    paymentDate: optionalString(value.paymentDate),
    deleted: value.deleted === true,
  };
}

// ---------------------------------------------------------------------------
// Cliente
// ---------------------------------------------------------------------------

export class AsaasClient {
  readonly #apiKey: string;
  readonly #baseUrl: string;
  readonly #fetch: typeof fetch;
  readonly #timeoutMs: number;
  readonly #userAgent: string;
  readonly #inFlight = new Map<string, Promise<AsaasPayment>>();
  readonly environment: AsaasEnvironment;

  constructor(
    credentials: AsaasCredentials,
    fetchImpl: typeof fetch = fetch,
    options: AsaasClientOptions = {},
  ) {
    if (!credentials || typeof credentials.apiKey !== "string" || !credentials.apiKey.trim()) {
      throw invalidInput("Credencial Asaas indisponível.");
    }
    this.#apiKey = credentials.apiKey.trim();
    this.#baseUrl = asaasBaseUrl(credentials.environment);
    this.environment = credentials.environment;
    this.#fetch = fetchImpl;
    this.#timeoutMs = options.timeoutMs ?? DEFAULT_TIMEOUT_MS;
    this.#userAgent = options.userAgent ?? DEFAULT_USER_AGENT;
  }

  /** Evita que a chave apareça se o cliente for serializado em log. */
  toJSON(): { provider: "asaas"; environment: AsaasEnvironment } {
    return { provider: "asaas", environment: this.environment };
  }

  async findOrCreateCustomer(input: AsaasCustomerInput): Promise<{ id: string }> {
    const cpfCnpj = normalizeCpfCnpj(input.cpfCnpj);
    const name = requireText(input.name, "Nome do cliente", 200);
    const externalReference = requireText(input.externalReference, "externalReference");

    // Mesma regra de todas as portas (_shared/asaas-customer.ts): ignora
    // excluídos e escolhe um entre os duplicados do CPF/CNPJ, em vez do primeiro.
    const customerConflict = (code: string): never => {
      if (code === "ambiguous_customer" || code === "ambiguous_lookup")
        throw new AsaasError(
          "asaas_reference_conflict",
          "Há mais de um cliente com este CPF/CNPJ no Asaas; confira no painel.",
          null,
          false,
        );
      throw invalidResponse();
    };
    const page = await this.#request(
      "GET",
      `/customers?cpfCnpj=${encodeURIComponent(cpfCnpj)}&limit=100&offset=0`,
    );
    const selection = selectAsaasCustomer(
      asaasCustomerList(page, customerConflict),
      { document: cpfCnpj, legalName: name, externalReference },
      customerConflict,
    );
    const existing = selection.customerId
      ? listData(page).find((item) => item.id === selection.customerId)
      : undefined;
    if (existing) {
      const id = existing.id as string;
      if (input.ensureNotificationDisabled === true && existing.notificationDisabled !== true) {
        const updated = await this.#request(
          "POST",
          `/customers/${requireProviderId(id, "Cliente Asaas")}`,
          { notificationDisabled: true },
        );
        if (!isObject(updated) || updated.id !== id) throw invalidResponse();
      }
      if (input.enableNotifications === true && existing.notificationDisabled !== false) {
        const updated = await this.#request(
          "POST",
          `/customers/${requireProviderId(id, "Cliente Asaas")}`,
          { notificationDisabled: false },
        );
        if (!isObject(updated) || updated.id !== id) throw invalidResponse();
      }
      return { id };
    }

    const body: JsonObject = {
      name,
      cpfCnpj,
      externalReference,
      // O Flow envia as próprias notificações; evita mensagens duplicadas do Asaas.
      notificationDisabled: input.enableNotifications !== true,
    };
    if (input.email?.trim()) body.email = input.email.trim();
    if (input.mobilePhone?.trim()) body.mobilePhone = input.mobilePhone.replace(/\D/g, "");

    const created = await this.#request("POST", "/customers", body);
    if (!isObject(created) || typeof created.id !== "string") throw invalidResponse();
    return { id: created.id };
  }

  createPayment(input: AsaasCreatePaymentInput): Promise<AsaasPayment> {
    let idempotencyKey: string;
    try {
      idempotencyKey = requireText(input.idempotencyKey, "idempotencyKey");
    } catch (error) {
      return Promise.reject(error);
    }
    const running = this.#inFlight.get(idempotencyKey);
    if (running) return running;
    const promise = this.#createPayment(input).finally(() => {
      this.#inFlight.delete(idempotencyKey);
    });
    this.#inFlight.set(idempotencyKey, promise);
    return promise;
  }

  async #createPayment(input: AsaasCreatePaymentInput): Promise<AsaasPayment> {
    const body = buildPaymentBody(input);
    const externalReference = body.externalReference as string;

    const existing = listData(
      await this.#request(
        "GET",
        `/payments?externalReference=${encodeURIComponent(externalReference)}`,
      ),
    )
      .filter((item) => item.externalReference === externalReference && item.deleted !== true)
      .map(parseAsaasPayment);
    if (existing.length > 0) {
      const payment = existing[0]!;
      if (payment.valueCents !== input.valueCents) {
        throw new AsaasError(
          "asaas_reference_conflict",
          "Já existe cobrança no Asaas com esta referência e valor diferente.",
          null,
          false,
        );
      }
      return payment;
    }

    return parseAsaasPayment(await this.#request("POST", "/payments", body));
  }

  async getPayment(id: string): Promise<AsaasPayment> {
    const paymentId = requireProviderId(id, "Id da cobrança");
    return parseAsaasPayment(await this.#request("GET", `/payments/${paymentId}`));
  }

  async getPixQrCode(
    id: string,
  ): Promise<{ encodedImage: string; payload: string; expirationDate: string }> {
    const paymentId = requireProviderId(id, "Id da cobrança");
    const value = await this.#request("GET", `/payments/${paymentId}/pixQrCode`);
    if (
      !isObject(value) ||
      typeof value.encodedImage !== "string" ||
      typeof value.payload !== "string" ||
      !value.payload ||
      typeof value.expirationDate !== "string"
    ) {
      throw invalidResponse();
    }
    return {
      encodedImage: value.encodedImage,
      payload: value.payload,
      expirationDate: value.expirationDate,
    };
  }

  async getBoletoIdentificationField(
    id: string,
  ): Promise<{ identificationField: string; barCode: string }> {
    const paymentId = requireProviderId(id, "Id da cobrança");
    const value = await this.#request("GET", `/payments/${paymentId}/identificationField`);
    if (
      !isObject(value) ||
      typeof value.identificationField !== "string" ||
      !value.identificationField ||
      typeof value.barCode !== "string"
    ) {
      throw invalidResponse();
    }
    return { identificationField: value.identificationField, barCode: value.barCode };
  }

  async cancelPayment(id: string): Promise<void> {
    const paymentId = requireProviderId(id, "Id da cobrança");
    const value = await this.#request("DELETE", `/payments/${paymentId}`);
    if (!isObject(value) || value.deleted !== true) throw invalidResponse();
  }

  /** Estorno total ou parcial. Devolve a cobrança como o Asaas a deixou. */
  async refundPayment(id: string, valueCents: bigint, description: string): Promise<AsaasPayment> {
    const paymentId = requireProviderId(id, "Id da cobrança");
    return parseAsaasPayment(
      await this.#request("POST", `/payments/${paymentId}/refund`, {
        value: centsToReais(valueCents),
        description,
      }),
    );
  }

  /**
   * Confere se a chave é aceita pelo Asaas (leitura do saldo, sem efeito).
   * Só diz se funcionou; o saldo não sai daqui.
   */
  async checkConnection(): Promise<void> {
    const value = await this.#request("GET", "/finance/balance");
    if (!isObject(value)) throw invalidResponse();
  }

  /**
   * Cria ou atualiza o webhook da conta para a URL informada (idempotente pela
   * URL: o mesmo endereço nunca ganha um segundo webhook). O token vai só no
   * corpo para o Asaas e nunca volta no resultado.
   */
  async upsertWebhook(input: AsaasWebhookInput): Promise<{ id: string; created: boolean }> {
    const url = requireText(input.url, "URL do webhook", 500);
    if (!url.startsWith("https://")) throw invalidInput("URL do webhook deve usar https.");
    const email = requireText(input.email, "E-mail do webhook", 200);
    if (!/^[^@\s]+@[^@\s]+\.[^@\s]+$/.test(email))
      throw invalidInput("E-mail do webhook inválido.");
    const body: JsonObject = {
      name: requireText(input.name, "Nome do webhook", 100),
      url,
      email,
      enabled: true,
      interrupted: false,
      apiVersion: 3,
      authToken: requireText(input.authToken, "Token do webhook", 255),
      sendType: "SEQUENTIALLY",
      events: [...input.events],
    };
    const existing = listData(await this.#request("GET", "/webhooks?limit=100")).find(
      (item) => item.url === url,
    );
    if (existing) {
      const id = requireProviderId(existing.id, "Id do webhook");
      await this.#request("PUT", `/webhooks/${id}`, body);
      return { id, created: false };
    }
    const created = await this.#request("POST", "/webhooks", body);
    if (!isObject(created)) throw invalidResponse();
    return { id: requireProviderId(created.id, "Id do webhook"), created: true };
  }

  async #request(method: "GET" | "POST" | "PUT" | "DELETE", path: string, body?: JsonObject) {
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
        error instanceof DOMException &&
        (error.name === "TimeoutError" || error.name === "AbortError");
      throw timeout
        ? new AsaasError("asaas_timeout", "O Asaas não respondeu a tempo.", null, true)
        : new AsaasError("asaas_unavailable", "O Asaas está indisponível no momento.", null, true);
    }

    if (!response.ok) throw await this.#httpError(response);

    try {
      return (await response.json()) as unknown;
    } catch {
      throw invalidResponse();
    }
  }

  async #httpError(response: Response): Promise<AsaasError> {
    const status = response.status;
    const providerErrors = await readProviderErrors(response, [this.#apiKey]);
    if (status === 401 || status === 403) {
      return new AsaasError(
        "asaas_unauthorized",
        `O Asaas recusou a credencial (${status}).`,
        status,
        false,
        providerErrors,
      );
    }
    if (status === 404) {
      return new AsaasError(
        "asaas_not_found",
        "Recurso não encontrado no Asaas.",
        status,
        false,
        providerErrors,
      );
    }
    if (status === 429) {
      return new AsaasError(
        "asaas_rate_limited",
        "Limite de requisições do Asaas atingido.",
        status,
        true,
        providerErrors,
      );
    }
    if (status >= 500) {
      return new AsaasError(
        "asaas_unavailable",
        `O Asaas está indisponível no momento (${status}).`,
        status,
        true,
        providerErrors,
      );
    }
    return new AsaasError(
      "asaas_request_rejected",
      `O Asaas recusou a requisição (${status}).`,
      status,
      false,
      providerErrors,
    );
  }
}

function buildPaymentBody(input: AsaasCreatePaymentInput): JsonObject {
  if (!["PIX", "BOLETO", "UNDEFINED"].includes(input.billingType)) {
    throw invalidInput("Forma de pagamento inválida.");
  }
  const body: JsonObject = {
    customer: requireProviderId(input.customer, "Cliente Asaas"),
    billingType: input.billingType,
    value: centsToReais(input.valueCents),
    dueDate: requireDate(input.dueDate),
    description: requireText(input.description, "Descrição", 500),
    externalReference: requireText(input.externalReference, "externalReference"),
  };

  if (input.fineBasisPoints !== undefined && input.fineBasisPoints !== 0) {
    body.fine = {
      value: basisPointsToPercent(input.fineBasisPoints, "Multa"),
      type: "PERCENTAGE",
    };
  } else if (input.fineBasisPoints !== undefined) {
    basisPointsToPercent(input.fineBasisPoints, "Multa");
  }

  if (input.interestMonthlyBasisPoints !== undefined && input.interestMonthlyBasisPoints !== 0) {
    body.interest = {
      // O Asaas interpreta `interest.value` como percentual ao mês.
      value: basisPointsToPercent(input.interestMonthlyBasisPoints, "Juros de mora"),
    };
  } else if (input.interestMonthlyBasisPoints !== undefined) {
    basisPointsToPercent(input.interestMonthlyBasisPoints, "Juros de mora");
  }

  if (input.discountBasisPoints !== undefined && input.discountBasisPoints !== 0) {
    const days = input.discountDueDateLimitDays ?? 0;
    if (!Number.isSafeInteger(days) || days < 0 || days > 365) {
      throw invalidInput("Prazo do desconto deve ser inteiro entre 0 e 365 dias.");
    }
    body.discount = {
      value: basisPointsToPercent(input.discountBasisPoints, "Desconto"),
      dueDateLimitDays: days,
      type: "PERCENTAGE",
    };
  } else if (input.discountBasisPoints !== undefined) {
    basisPointsToPercent(input.discountBasisPoints, "Desconto");
  }

  return body;
}

async function readProviderErrors(
  response: Response,
  secrets: readonly string[],
): Promise<AsaasProviderError[]> {
  let payload: unknown;
  try {
    payload = await response.json();
  } catch {
    return [];
  }
  if (!isObject(payload) || !Array.isArray(payload.errors)) return [];
  return payload.errors
    .filter(isObject)
    .slice(0, 10)
    .map((item) => ({
      code: redactAsaasSecrets(String(item.code ?? "unknown"), secrets).slice(0, 100),
      description: redactAsaasSecrets(String(item.description ?? ""), secrets).slice(0, 300),
    }));
}
