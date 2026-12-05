import {
  BankingIdempotencyConflictError,
  BankingInvalidRequestError,
  type BankingAddress,
} from "./banking-provider.ts";
import { type JsonObject, objectAt, textAt } from "./paglog-client.ts";
import {
  type StarkClient,
  StarkOutcomeUnknownError,
  type StarkPublicKeySource,
  starkReference,
  StarkRejectedError,
  StarkResponseError,
  verifyStarkSignature,
} from "./stark-client.ts";
import { centsToStarkAmount, starkAmountToCents } from "./stark-money.ts";
import type {
  ChargeResult,
  ChargeStatus,
  CreateChargeInput,
  ExternalCustomer,
  ExternalRecipient,
  PaymentCustomerInput,
  PaymentEventType,
  PaymentMethod,
  PaymentProvider,
  RecipientInput,
  RefundInput,
  RefundResult,
  Settlement,
  SplitAllocation,
  VerifiedPaymentEvent,
  WebhookAccount,
  WebhookRequest,
} from "./payment-provider.ts";

export const STARK_BLOCKED_MESSAGE = "sem conexão da Stark nesta instância";

export class StarkBlockedError extends Error {
  readonly retryable = false;
  constructor(
    readonly method: string,
    detail: string = STARK_BLOCKED_MESSAGE,
  ) {
    super(`StarkProvider.${method}: ${detail}.`);
    this.name = "StarkBlockedError";
  }
}

/** Assinatura ausente ou que não confere com a chave pública da Stark. */
export class StarkSignatureError extends Error {
  readonly retryable = false;
  constructor() {
    super("Assinatura do evento da Stark inválida.");
    this.name = "StarkSignatureError";
  }
}

/** Evento autêntico de outro workspace, ou sem workspace: nunca vale para a conta que o recebeu. */
export class StarkWorkspaceMismatchError extends Error {
  readonly retryable = false;
  constructor() {
    super("Evento da Stark de outro workspace.");
    this.name = "StarkWorkspaceMismatchError";
  }
}

/** Evento autêntico, sem tipo canônico na EVA: transferência, `updated`, estorno em andamento. */
export class StarkUnhandledEventError extends Error {
  readonly retryable = false;
  constructor() {
    super("Evento da Stark sem tratamento na EVA.");
    this.name = "StarkUnhandledEventError";
  }
}

export interface StarkProviderDeps {
  client: StarkClient;
  /** Id do workspace da conexão: o que fica nele não vira split. */
  workspaceId: string;
  /** Devolve o documento real de um `cpfToken`: o documento cru nunca passa pelo contrato. */
  resolveTaxId: (token: string) => Promise<string>;
  /** recipientCode da EVA para o `receiverId` do Split Receiver. Sem ele, só o próprio workspace. */
  resolveSplitReceiver?: (recipientCode: string) => Promise<string>;
  /** Endereço do pagador, obrigatório no boleto, pelo id interno do cliente. Sem ele, só Pix. */
  resolvePayerAddress?: (internalCustomerId: string) => Promise<BankingAddress>;
}

type ChargeKind = "invoice" | "boleto";

const PLURAL: Readonly<Record<ChargeKind, string>> = { invoice: "invoices", boleto: "boletos" };
const METHOD_KIND: Readonly<Record<PaymentMethod, ChargeKind>> = {
  PIX: "invoice",
  BOLETO: "boleto",
};

/** Mínimo da doc para `amount` de boleto. */
const BOLETO_MIN_CENTS = 200n;

/** Vencida continua pagável até expirar. `voided` não tem sentido descrito na doc e fica de fora. */
const INVOICE_STATUSES: Readonly<Record<string, ChargeStatus>> = {
  created: "PENDING",
  overdue: "PENDING",
  paid: "PAID",
  canceled: "CANCELLED",
  expired: "EXPIRED",
};

/** Boleto `failed` não chegou a ser registrado: não há o que pagar. */
const BOLETO_STATUSES: Readonly<Record<string, ChargeStatus>> = {
  created: "PENDING",
  registered: "PENDING",
  overdue: "PENDING",
  paid: "PAID",
  canceled: "CANCELLED",
  failed: "CANCELLED",
};

const STATUSES: Readonly<Record<ChargeKind, Readonly<Record<string, ChargeStatus>>>> = {
  invoice: INVOICE_STATUSES,
  boleto: BOLETO_STATUSES,
};

/** `paid` confirma; `credited` é o dinheiro no saldo. O banco aplica a baixa uma vez só. */
const EVENT_TYPES: Readonly<Record<ChargeKind, Readonly<Record<string, PaymentEventType>>>> = {
  invoice: {
    created: "CHARGE_CREATED",
    overdue: "CHARGE_PENDING",
    paid: "PAYMENT_CONFIRMED",
    credited: "PAYMENT_SETTLED",
    canceled: "CHARGE_CANCELLED",
    expired: "CHARGE_EXPIRED",
    reversed: "REFUND_CONFIRMED",
  },
  boleto: {
    created: "CHARGE_CREATED",
    registered: "CHARGE_PENDING",
    overdue: "CHARGE_PENDING",
    paid: "PAYMENT_CONFIRMED",
    credited: "PAYMENT_SETTLED",
    canceled: "CHARGE_CANCELLED",
  },
};

const lookupIn = <T>(table: Readonly<Record<string, T>>, key: unknown): T | undefined =>
  typeof key === "string" && Object.hasOwn(table, key) ? table[key] : undefined;

const isChargeKind = (value: unknown): value is ChargeKind =>
  value === "invoice" || value === "boleto";

function parseExternalId(externalId: string): { kind: ChargeKind; id: string } {
  const [kind, id, ...rest] = externalId.split("/");
  if (!isChargeKind(kind) || !id || !/^\d+$/.test(id) || rest.length > 0) {
    throw new BankingInvalidRequestError("Id de cobrança da Stark inválido.");
  }
  return { kind, id };
}

/** Só campos da cobrança: nome, documento e endereço do pagador nunca entram em `raw`. */
function chargeRaw(entity: JsonObject): JsonObject {
  const raw: JsonObject = {};
  for (const field of ["id", "status", "amount", "nominalAmount", "due", "fee", "tags"]) {
    if (entity[field] !== undefined) raw[field] = entity[field];
  }
  return raw;
}

const SAO_PAULO_DATE = new Intl.DateTimeFormat("en-CA", { timeZone: "America/Sao_Paulo" });

/** A API responde em UTC: o fim do dia de Brasília cai no dia seguinte. */
function dueDateOf(value: unknown): string {
  const date = new Date(textAt(value) ?? "");
  if (Number.isNaN(date.getTime())) {
    throw new StarkResponseError("Cobrança da Stark sem vencimento.");
  }
  return SAO_PAULO_DATE.format(date);
}

function normalizedTaxId(value: string): string {
  const digits = value.replace(/\D/g, "");
  if (digits.length !== 11 && digits.length !== 14) {
    throw new BankingInvalidRequestError("Documento do pagador inválido para a Stark.");
  }
  return digits;
}

function headerValue(headers: WebhookRequest["headers"], wanted: string): string | undefined {
  for (const [name, value] of Object.entries(headers)) {
    if (name.toLowerCase() === wanted) return value?.trim() || undefined;
  }
  return undefined;
}

function toEvent(rawBody: Uint8Array, workspaceId: string): VerifiedPaymentEvent {
  let parsed: unknown;
  try {
    parsed = JSON.parse(new TextDecoder().decode(rawBody));
  } catch {
    throw new StarkResponseError("Evento da Stark ilegível.");
  }
  const event = objectAt(objectAt(parsed)?.event);
  const log = objectAt(event?.log);
  const eventId = textAt(event?.id);
  const subscription = event?.subscription;
  if (!event || !log || !eventId) throw new StarkResponseError("Evento da Stark incompleto.");
  if (textAt(event.workspaceId) !== workspaceId) throw new StarkWorkspaceMismatchError();
  if (!isChargeKind(subscription)) throw new StarkUnhandledEventError();

  const eventType = lookupIn(EVENT_TYPES[subscription], log.type);
  if (!eventType) throw new StarkUnhandledEventError();
  const entity = objectAt(log[subscription]);
  const id = textAt(entity?.id);
  const occurredAt = textAt(log.created) ?? textAt(event.created);
  if (!entity || !id || !occurredAt) throw new StarkResponseError("Evento da Stark incompleto.");

  const amountCents = entity.amount === undefined ? undefined : starkAmountToCents(entity.amount);
  return {
    eventId,
    eventType,
    occurredAt,
    externalChargeId: `${subscription}/${id}`,
    ...(amountCents !== undefined && amountCents > 0n ? { amountCents } : {}),
    payload: {
      subscription,
      logId: textAt(log.id) ?? null,
      logType: log.type,
      workspaceId,
    },
  };
}

/**
 * Adapter de cobrança da Stark: Pix por Invoice e boleto por Boleto, com o id externo no formato da
 * própria Stark ("invoice/123", "boleto/123"), porque os dois recursos têm rotas separadas.
 *
 * Sem `deps` nada é chamado: é assim que o roteamento o instancia enquanto não há conexão. A chave
 * pública é separada porque o processador de eventos não fala por nenhuma empresa: ele informa a
 * conta do evento, e o ambiente dela escolhe a chave.
 *
 * Invoice e Boleto não têm externalId. A chave da EVA vira uma tag, e a tag é consultada antes de
 * criar: repetir depois de um timeout acha a cobrança em vez de criar outra. A tag pode demorar a
 * aparecer, então a trava continua sendo a reserva de quem chama (issueGatewayCharge).
 *
 * Continuam bloqueados: recebedor (Split Receiver pede conta bancária que RecipientInput não abre),
 * estorno (PATCH do valor não tem idempotência: repetir estornaria de novo) e liquidação (a Stark
 * avisa por `credited` no webhook; não há consulta por cobrança e recebedor).
 */
export class StarkProvider implements PaymentProvider {
  readonly providerName = "stark";

  /** A API não tem cadastro de cliente: nome e documento ficam só na memória desta instância. */
  readonly #payers = new Map<string, { name: string; taxId: string; customerId: string }>();

  constructor(
    private readonly deps?: StarkProviderDeps,
    private readonly publicKeysFor?: (
      environment: WebhookAccount["environment"],
    ) => StarkPublicKeySource,
  ) {}

  private connected(method: string): StarkProviderDeps {
    if (!this.deps) throw new StarkBlockedError(method);
    return this.deps;
  }

  /** Nenhuma chamada: Invoice e Boleto levam nome e documento na própria cobrança. */
  async createCustomer(input: PaymentCustomerInput): Promise<ExternalCustomer> {
    const { resolveTaxId } = this.connected("createCustomer");
    const taxId = normalizedTaxId(await resolveTaxId(input.cpfToken));
    const externalId = await starkReference(`payer:${input.internalCustomerId}`);
    this.#payers.set(externalId, {
      name: input.name,
      taxId,
      customerId: input.internalCustomerId,
    });
    return { externalId, status: "ACTIVE" };
  }

  async createRecipient(_input: RecipientInput): Promise<ExternalRecipient> {
    throw new StarkBlockedError(
      "createRecipient",
      "Split Receiver pede agência e conta, que RecipientInput não traz abertos",
    );
  }

  async createCharge(input: CreateChargeInput): Promise<ChargeResult> {
    const { client } = this.connected("createCharge");
    const allocated = input.allocations.reduce((sum, item) => sum + item.amountCents, 0n);
    if (input.amountCents <= 0n || allocated !== input.amountCents) {
      throw new BankingInvalidRequestError("Split da cobrança não fecha com o valor.");
    }
    if (!/^\d{4}-\d{2}-\d{2}$/.test(input.dueDate)) {
      throw new BankingInvalidRequestError("Vencimento precisa de data no formato ISO.");
    }
    const payer = this.#payers.get(input.externalCustomerId ?? "");
    if (!payer) {
      throw new BankingInvalidRequestError("Cobrança da Stark sem pagador desta conexão.");
    }

    const kind = METHOD_KIND[input.method];
    const reference = await starkReference(input.idempotencyKey);
    const splits = await this.splits(input.allocations);
    const common: JsonObject = {
      amount: centsToStarkAmount(input.amountCents),
      name: payer.name,
      taxId: payer.taxId,
      // Sem estes campos a Stark cobra 2% de multa e 1% de juros ao mês por padrão.
      fine: 0,
      interest: 0,
      tags: [reference],
      ...(splits.length > 0 ? { splits } : {}),
    };
    const entity =
      kind === "invoice"
        ? this.invoiceBody(common, input)
        : await this.boletoBody(common, input, payer.customerId);

    const found = await this.findByReference(kind, reference);
    if (found) {
      const charge = this.toChargeResult(kind, found);
      if (charge.amountCents !== input.amountCents) {
        throw new BankingIdempotencyConflictError(input.idempotencyKey);
      }
      return charge;
    }

    const outcome = await client.write("POST", `/${kind}`, { [PLURAL[kind]]: [entity] });
    if (outcome.kind === "rejected") {
      throw new StarkRejectedError(outcome.httpStatus, outcome.codes, outcome.message);
    }
    if (outcome.kind === "uncertain") {
      throw new StarkOutcomeUnknownError("criação de cobrança", outcome.reason);
    }
    // Daqui em diante a cobrança existe: resposta estranha é incerteza, nunca falha de criação.
    let charge: ChargeResult;
    try {
      const list = outcome.result[PLURAL[kind]];
      const created = Array.isArray(list) ? objectAt(list[0]) : undefined;
      if (!created) throw new StarkResponseError("Criação sem a cobrança na resposta.");
      charge = this.toChargeResult(kind, created);
    } catch {
      throw new StarkOutcomeUnknownError("criação de cobrança", "UNREADABLE_RESPONSE");
    }
    if (charge.amountCents !== input.amountCents) {
      throw new StarkOutcomeUnknownError("criação de cobrança", "UNREADABLE_RESPONSE");
    }
    return charge;
  }

  async getCharge(externalId: string): Promise<ChargeResult> {
    this.connected("getCharge");
    const { kind, id } = parseExternalId(externalId);
    return this.toChargeResult(kind, await this.readCharge(kind, id));
  }

  /** Lê antes para falhar sem efeito. Cobrança já cancelada devolve o que está lá. */
  async cancelCharge(externalId: string, _idempotencyKey: string): Promise<ChargeResult> {
    const { client } = this.connected("cancelCharge");
    const { kind, id } = parseExternalId(externalId);
    const charge = this.toChargeResult(kind, await this.readCharge(kind, id));
    if (charge.status === "CANCELLED") return charge;
    if (charge.status !== "PENDING") {
      throw new StarkResponseError("Só cobrança ainda não paga pode ser cancelada na Stark.");
    }

    const outcome =
      kind === "invoice"
        ? await client.write("PATCH", `/invoice/${id}`, { status: "canceled" })
        : await client.write("DELETE", `/boleto/${id}`);
    if (outcome.kind === "rejected") {
      throw new StarkRejectedError(outcome.httpStatus, outcome.codes, outcome.message);
    }
    if (outcome.kind === "uncertain") {
      throw new StarkOutcomeUnknownError("cancelamento de cobrança", outcome.reason);
    }
    // A resposta do DELETE de boleto, na doc, ainda mostra o status anterior.
    return { ...charge, status: "CANCELLED" };
  }

  async refundCharge(_input: RefundInput): Promise<RefundResult> {
    throw new StarkBlockedError(
      "refundCharge",
      "o estorno da Stark é um PATCH de valor sem idempotência, e repetir estornaria de novo",
    );
  }

  async getSettlements(_input: {
    from: string;
    to: string;
    cursor?: string;
  }): Promise<{ items: Settlement[]; nextCursor?: string }> {
    throw new StarkBlockedError(
      "getSettlements",
      "a liquidação chega pelo log `credited` do webhook, sem consulta por recebedor",
    );
  }

  async verifyWebhook(request: WebhookRequest): Promise<VerifiedPaymentEvent> {
    const { account } = request;
    if (!this.publicKeysFor || !account) throw new StarkBlockedError("verifyWebhook");
    const keys = this.publicKeysFor(account.environment);
    const signature = headerValue(request.headers, "digital-signature");
    if (!signature || !(await verifyStarkSignature(request.rawBody, signature, keys))) {
      throw new StarkSignatureError();
    }
    return toEvent(request.rawBody, account.accountRef);
  }

  private invoiceBody(common: JsonObject, input: CreateChargeInput): JsonObject {
    return {
      ...common,
      // Fim do dia de Brasília: a Invoice vence em data e hora, e a EVA fala só em data.
      due: `${input.dueDate}T23:59:59.000000-03:00`,
      ...(input.description?.trim()
        ? { descriptions: [{ key: "Descrição", value: input.description.trim() }] }
        : {}),
    };
  }

  private async boletoBody(
    common: JsonObject,
    input: CreateChargeInput,
    customerId: string,
  ): Promise<JsonObject> {
    const { resolvePayerAddress } = this.connected("createCharge");
    if (!resolvePayerAddress) {
      throw new StarkBlockedError("createCharge", "boleto da Stark exige o endereço do pagador");
    }
    if (input.amountCents < BOLETO_MIN_CENTS) {
      throw new BankingInvalidRequestError("Boleto da Stark tem mínimo de R$ 2,00.");
    }
    const address = await resolvePayerAddress(customerId);
    return {
      ...common,
      due: input.dueDate,
      streetLine1: `${address.street}, ${address.number}`,
      // Obrigatório na doc, mesmo sem complemento.
      streetLine2: address.complement?.trim() || "-",
      district: address.district,
      city: address.city,
      stateCode: address.state,
      zipCode: address.postalCode,
      ...(input.description?.trim() ? { descriptions: [{ text: input.description.trim() }] } : {}),
    };
  }

  /** O que fica no workspace da conexão não vira split: o resto da cobrança já cai nele. */
  private async splits(allocations: SplitAllocation[]): Promise<JsonObject[]> {
    const { workspaceId, resolveSplitReceiver } = this.connected("createCharge");
    const splits: JsonObject[] = [];
    for (const item of allocations) {
      if (item.recipientCode === workspaceId) continue;
      const receiverId = await resolveSplitReceiver?.(item.recipientCode);
      if (!receiverId) throw new BankingInvalidRequestError("Recebedor sem cadastro na Stark.");
      splits.push({ receiverId, amount: centsToStarkAmount(item.amountCents) });
    }
    return splits;
  }

  /** Duas cobranças com a mesma tag é dúvida para pessoa, nunca motivo para criar a terceira. */
  private async findByReference(
    kind: ChargeKind,
    reference: string,
  ): Promise<JsonObject | undefined> {
    const { client } = this.connected("createCharge");
    const list = (await client.read(`/${kind}?tags=${reference}&limit=2`))[PLURAL[kind]];
    if (!Array.isArray(list)) throw new StarkResponseError("Lista de cobranças da Stark ilegível.");
    if (list.length > 1) {
      throw new StarkOutcomeUnknownError("criação de cobrança", "UNREADABLE_RESPONSE");
    }
    return objectAt(list[0]);
  }

  private async readCharge(kind: ChargeKind, id: string): Promise<JsonObject> {
    const { client } = this.connected("getCharge");
    const entity = objectAt((await client.read(`/${kind}/${id}`))[kind]);
    if (!entity) throw new StarkResponseError("Cobrança da Stark ilegível.");
    return entity;
  }

  private toChargeResult(kind: ChargeKind, entity: JsonObject): ChargeResult {
    const { client } = this.connected("getCharge");
    const id = textAt(entity.id);
    const status = lookupIn(STATUSES[kind], entity.status);
    if (!id) throw new StarkResponseError("Cobrança da Stark sem id.");
    if (!status) throw new StarkResponseError("Status de cobrança não documentado pela Stark.");
    const common = {
      externalId: `${kind}/${id}`,
      status,
      amountCents: starkAmountToCents(entity.amount),
      dueDate: dueDateOf(entity.due),
      raw: chargeRaw(entity),
    };
    if (kind === "invoice") {
      const brcode = textAt(entity.brcode);
      return {
        ...common,
        method: "PIX",
        paymentUrl: textAt(entity.link) ?? "",
        ...(brcode ? { pixCopyPaste: brcode } : {}),
      };
    }
    const barCode = textAt(entity.barCode);
    return {
      ...common,
      method: "BOLETO",
      // Rota pública da doc: o PDF do boleto dispensa autenticação.
      paymentUrl: client.publicUrl(`/boleto/${id}/pdf`),
      ...(barCode ? { boletoBarcode: barCode } : {}),
    };
  }
}
