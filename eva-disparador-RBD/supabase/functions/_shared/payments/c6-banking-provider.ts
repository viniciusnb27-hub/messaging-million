import {
  assertIdempotencyKey,
  assertInternalTransferInput,
  assertMovementInput,
  assertSplitInput,
  BankingIdempotencyConflictError,
  BankingInvalidRequestError,
  requireBankingCapability,
  type BankingAccount,
  type BankingBalance,
  type BankingCapability,
  type BankingConnection,
  type BankingMovement,
  type BankingMovementKind,
  type BankingOperationLookup,
  type BankingProvider,
  type BankingSplitInput,
  type BankingStatementEntry,
  type BankingStatementInput,
  type BankingStatementPage,
  type BankingUncertainReason,
  type InternalTransferInput,
  type OpenBankingAccountInput,
  type PixKeyType,
  type PixOutInput,
} from "./banking-provider.ts";
import {
  C6BlockedError,
  type C6Client,
  type C6Outcome,
  C6ResponseError,
  type C6SendOutcome,
  type JsonObject,
  objectAt,
  textAt,
} from "./c6-client.ts";
import {
  paglogDescription,
  paglogReference,
  redactProviderMessage,
  sha256Hex,
} from "./paglog-client.ts";
import { centsToReais, reaisToCents } from "./paglog-money.ts";

// Banco C6 (desligado): fala só o que statement-api.yaml (2.0.1), schedule-payments.yaml (1.1.0) e
// /apis/errors documentam. Nada liga este adaptador: nenhuma rota o constrói, o transporte padrão do
// C6Client recusa o envio e o claim do diário exige a flag eva.bank_payouts.
//
// A API de pagamentos NÃO paga: ela cadastra o lote e o submete à aprovação de uma pessoa no web
// banking. O fluxo é POST /decode, GET /{group_id}/items e POST /submit. Por isso movimento aceito
// volta sempre PROCESSING, e só o status PROCESSED do item vira COMPLETED. Sem aprovação, nada sai.
//
// A API não tem idempotência: nenhum header ou campo de chave, e /decode cria grupo novo a cada
// chamada. Quem garante o contrato é o diário: chave usada nunca volta a /decode nem a /submit.
// - group_id e item_id vão ao diário ANTES do /submit. Falhou gravar, não submete: lote sem
//   submissão não vai para aprovação, então nunca há pagamento que o diário não conheça.
// - Repetir a chave consulta os itens do grupo e devolve o status atual, sem enviar nada.
// - Timeout no /decode deixa a chave em UNKNOWN sem grupo conhecido. A doc não lista grupos, e essa
//   chave não resolve sozinha; o lote órfão nunca é submetido.
//
// OPERATION_LOOKUP fica de fora: o C6 não busca pela chave da EVA, só por group_id, e o extrato não
// promete devolver a descrição do pagamento. O UNKNOWN se resolve repetindo a mesma chave.

const DAY_MS = 24 * 60 * 60 * 1000;
const MAX_STATEMENT_DAYS = 30;
const DECODE_ATTEMPTS = 3;
const DECODE_WAIT_MS = 1_000;
const MAX_PAYMENT_DESCRIPTION = 100;

const STATEMENT_PATH = "/v1/statement";
const PAYMENTS_PATH = "/v1/schedule_payments";

/** A doc mostra este Content-Type como obrigatório também nos GET de /schedule_payments. */
const PAYMENTS_READ_CONTENT_TYPE = "application/x-www-form-urlencoded";

/** Recusa firme: a doc de erros diz que o pedido não foi aceito. 429 e 5xx não provam isso. */
const FIRM_REFUSALS: ReadonlySet<number> = new Set([400, 401, 403, 404, 422]);

/** Capacidades provadas pela doc. PIX_OUT depende de aprovação humana: ver o topo do arquivo. */
export const C6_BANKING_CAPABILITIES: readonly BankingCapability[] = [
  "BALANCE",
  "STATEMENT",
  "PIX_OUT",
];

/** Formatos do `pix_key` da doc. */
const PIX_KEY_FORMATS: Readonly<Record<PixKeyType, RegExp>> = {
  CPF: /^[0-9]{11}$/,
  CNPJ: /^[0-9]{14}$/,
  PHONE: /^\+[1-9][0-9]\d{5,14}$/,
  EMAIL: /^[A-Z0-9a-z._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,6}$/,
  EVP: /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/,
};

/** Só o que a doc define. Status fora daqui nunca vira resultado firme. */
const ITEM_STATUSES: Readonly<Record<string, "PROCESSING" | "COMPLETED" | "REJECTED">> = {
  READ_DATA: "PROCESSING",
  SCHEDULED: "PROCESSING",
  PROCESSING: "PROCESSING",
  PROCESSED: "COMPLETED",
  ERROR: "REJECTED",
  DECODE_ERROR: "REJECTED",
  SCHEDULING_CANCELLED: "REJECTED",
};

export type C6PaymentKind = "PIX_OUT" | "BOLETO";

type WithBoletoKind<M> = M extends unknown
  ? Omit<M, "kind"> & { kind: BankingMovementKind | "BOLETO" }
  : never;

/** O contrato não tem boleto: o tipo daqui alarga `kind` sem mexer em BankingMovement. */
export type C6Movement = WithBoletoKind<BankingMovement>;
export type C6SettledMovement = Exclude<C6Movement, { status: "UNKNOWN" }>;

export type C6JournalClaim =
  | { state: "CLAIMED" }
  | { state: "EXISTING"; fingerprint: string; movement?: C6SettledMovement };

/** Mesma porta de createBankMovementJournal. Guarda hash do pedido, nunca a chave Pix. */
export interface C6MovementJournal {
  /** Atômico: só um chamador recebe CLAIMED para a mesma chave. */
  claim(idempotencyKey: string, fingerprint: string): Promise<C6JournalClaim>;
  settle(idempotencyKey: string, movement: C6SettledMovement): Promise<void>;
}

export interface C6BankingDeps {
  connection: BankingConnection;
  client: C6Client;
  /** Conta da credencial. A API não recebe conta: o token já fala por uma só. */
  accountRef: string;
  journal: C6MovementJournal;
  /** Devolve o valor real de um `keyToken` ou `taxIdToken`. */
  resolveToken: (token: string) => Promise<string>;
  /** `uploader_name`: aparece para quem aprova no web banking. */
  uploaderName: string;
  now?: () => number;
  sleep?: (ms: number) => Promise<void>;
}

/** Fora do contrato e de `capabilities`: BankingCapability não tem boleto. */
export interface C6BoletoInput {
  idempotencyKey: string;
  sourceAccountId: string;
  amountCents: bigint;
  /** Código de barras de 44 dígitos, como `bar_code`. */
  barCode: string;
  description?: string;
  metadata: Record<string, string>;
}

interface PaymentPlan {
  kind: C6PaymentKind;
  productType: "PIX" | "BOLETO";
  input: Pick<C6BoletoInput, "idempotencyKey" | "sourceAccountId" | "amountCents" | "description">;
  content: string;
  /** Sem o dado sensível em claro: entra no hash do diário. */
  fingerprintParts: string[];
}

type PaymentBase = {
  idempotencyKey: string;
  kind: C6PaymentKind;
  sourceAccountId: string;
  amountCents: bigint;
};

type WriteOutcome =
  | Extract<C6Outcome, { kind: "ok" }>
  | { kind: "refused"; raw: JsonObject }
  | { kind: "uncertain"; reason: BankingUncertainReason };

type ItemsOutcome =
  | { kind: "ok"; items: JsonObject[] }
  | { kind: "refused"; raw: JsonObject }
  | { kind: "uncertain" };

type DecodeCheck = { state: "ready"; itemId: string } | { state: "refused"; raw: JsonObject };

const lookupIn = <T>(table: Readonly<Record<string, T>>, key: unknown): T | undefined =>
  typeof key === "string" && Object.hasOwn(table, key) ? table[key] : undefined;

const parseObject = (text: string): JsonObject | undefined => {
  try {
    return objectAt(JSON.parse(text));
  } catch {
    return undefined;
  }
};

function moneyAt(value: unknown, label: string): bigint {
  try {
    return reaisToCents(value);
  } catch {
    throw new C6ResponseError(`${label} do C6 fora do formato documentado.`);
  }
}

const dateOnly = (value: string): string => {
  const date = value.slice(0, 10);
  if (!/^\d{4}-\d{2}-\d{2}$/.test(date) || Number.isNaN(Date.parse(date))) {
    throw new BankingInvalidRequestError("Período do extrato precisa de data no formato ISO.");
  }
  return date;
};

function statementEntry(value: unknown): BankingStatementEntry {
  const entry = objectAt(value);
  const externalId = textAt(entry?.reference);
  const occurredAt = textAt(entry?.created_at);
  const direction =
    entry?.operation_type === "INCOMING"
      ? "CREDIT"
      : entry?.operation_type === "OUTGOING"
        ? "DEBIT"
        : undefined;
  if (!entry || !externalId || !occurredAt || !direction) {
    throw new C6ResponseError("Lançamento do extrato fora do formato documentado.");
  }
  const amountCents = moneyAt(entry.amount, "Lançamento");
  if (amountCents < 0n) {
    throw new C6ResponseError("Lançamento do extrato fora do formato documentado.");
  }
  const description = textAt(entry.description) ?? textAt(entry.title);
  return {
    externalId,
    occurredAt,
    direction,
    amountCents,
    ...(description ? { description } : {}),
  };
}

/** Só o que não repete o destino: `error_message` traz a chave Pix, e sai redigida. */
function itemRaw(item: JsonObject): JsonObject {
  const message = textAt(item.error_message);
  return {
    ...(textAt(item.status) ? { status: item.status } : {}),
    ...(textAt(item.product_type) ? { productType: item.product_type } : {}),
    ...(textAt(item.transaction_date) ? { transactionDate: item.transaction_date } : {}),
    ...(message ? { errorMessage: redactProviderMessage(message) } : {}),
  };
}

const itemAmountIs = (item: JsonObject, amountCents: bigint): boolean => {
  try {
    return reaisToCents(item.amount) === amountCents;
  } catch {
    return false;
  }
};

const itemsOf = (text: string): JsonObject[] | undefined => {
  const items = parseObject(text)?.items;
  if (!Array.isArray(items) || !items.every((item) => objectAt(item))) return undefined;
  return items as JsonObject[];
};

const externalIdOf = (groupId: string, itemId: string): string => `${groupId}/${itemId}`;

const splitExternalId = (externalId: string | undefined): [string, string] | undefined => {
  const parts = externalId?.split("/") ?? [];
  return parts.length === 2 && parts[0] && parts[1] ? [parts[0], parts[1]] : undefined;
};

export class C6BankingProvider implements BankingProvider {
  readonly connection: BankingConnection;
  readonly capabilities: ReadonlySet<BankingCapability> = new Set(C6_BANKING_CAPABILITIES);

  private readonly now: () => number;
  private readonly sleep: (ms: number) => Promise<void>;

  constructor(readonly deps: C6BankingDeps) {
    this.connection = deps.connection;
    this.now = deps.now ?? Date.now;
    this.sleep = deps.sleep ?? ((ms) => new Promise((resolve) => setTimeout(resolve, ms)));
  }

  async openAccount(input: OpenBankingAccountInput): Promise<BankingAccount> {
    assertIdempotencyKey(input.idempotencyKey);
    requireBankingCapability(
      this,
      input.holder.kind === "PF" ? "OPEN_ACCOUNT_PF" : "OPEN_ACCOUNT_PJ",
    );
    throw new C6BlockedError("banking.openAccount");
  }

  async getAccount(_externalAccountId: string): Promise<BankingAccount> {
    requireBankingCapability(this, "ACCOUNT_STATUS");
    throw new C6BlockedError("banking.getAccount");
  }

  async getBalance(externalAccountId: string): Promise<BankingBalance> {
    requireBankingCapability(this, "BALANCE");
    this.assertOwnAccount("getBalance", externalAccountId);
    const body = await this.deps.client.read(`${STATEMENT_PATH}/balance`);
    if (body.currency_code !== "BRL") {
      throw new C6ResponseError("Saldo do C6 em moeda fora do contrato.");
    }
    return {
      externalAccountId,
      currency: "BRL",
      availableCents: moneyAt(body.available, "Saldo"),
      blockedCents: moneyAt(body.locked, "Saldo"),
      asOf: textAt(body.date) ?? new Date(this.now()).toISOString(),
    };
  }

  /** Sem paginação na doc: a resposta é a página inteira, e cursor não tem significado. */
  async getStatement(input: BankingStatementInput): Promise<BankingStatementPage> {
    requireBankingCapability(this, "STATEMENT");
    this.assertOwnAccount("getStatement", input.externalAccountId);
    if (input.cursor) throw new BankingInvalidRequestError("Extrato do C6 não tem cursor.");
    const from = dateOnly(input.from);
    const to = dateOnly(input.to);
    const days = (Date.parse(to) - Date.parse(from)) / DAY_MS;
    if (days < 0 || days > MAX_STATEMENT_DAYS) {
      throw new BankingInvalidRequestError("Período do extrato do C6 vai de 0 a 30 dias.");
    }
    const query = `start_date=${encodeURIComponent(from)}&end_date=${encodeURIComponent(to)}`;
    const { entries } = await this.deps.client.read(`${STATEMENT_PATH}/?${query}`);
    if (!Array.isArray(entries)) throw new C6ResponseError("Extrato do C6 ilegível.");
    return { items: entries.map(statementEntry) };
  }

  /** A doc não tem transferência entre contas: só pagamento de boleto e Pix. */
  async internalTransfer(input: InternalTransferInput): Promise<BankingMovement> {
    assertInternalTransferInput(input);
    requireBankingCapability(this, "INTERNAL_TRANSFER");
    throw new C6BlockedError("banking.internalTransfer");
  }

  /** PROCESSING no melhor caso: o Pix só sai depois que uma pessoa aprova no web banking. */
  async pixOut(input: PixOutInput): Promise<BankingMovement> {
    assertMovementInput(input);
    requireBankingCapability(this, "PIX_OUT");
    this.assertOwnAccount("pixOut", input.sourceAccountId);
    const pixKey = await this.deps.resolveToken(input.destination.keyToken);
    if (!PIX_KEY_FORMATS[input.destination.keyType].test(pixKey)) {
      throw new BankingInvalidRequestError("Chave Pix fora do formato do tipo informado.");
    }
    await this.assertPixHolder(input, pixKey);
    const movement = await this.schedule({
      kind: "PIX_OUT",
      productType: "PIX",
      input,
      content: pixKey,
      fingerprintParts: [input.destination.keyType, await sha256Hex(pixKey)],
    });
    return movement as BankingMovement;
  }

  /** Mesmo fluxo do Pix, com a mesma aprovação humana. Chave no mesmo espaço dos outros movimentos. */
  async payBoleto(input: C6BoletoInput): Promise<C6Movement> {
    assertMovementInput(input);
    this.assertOwnAccount("payBoleto", input.sourceAccountId);
    if (!/^\d{44}$/.test(input.barCode)) {
      throw new BankingInvalidRequestError("Código de barras do boleto precisa de 44 dígitos.");
    }
    return await this.schedule({
      kind: "BOLETO",
      productType: "BOLETO",
      input,
      content: input.barCode,
      fingerprintParts: [input.barCode],
    });
  }

  async split(input: BankingSplitInput): Promise<BankingMovement> {
    assertSplitInput(input);
    requireBankingCapability(this, "SPLIT");
    throw new C6BlockedError("banking.split");
  }

  async lookupOperation(idempotencyKey: string): Promise<BankingOperationLookup> {
    assertIdempotencyKey(idempotencyKey);
    requireBankingCapability(this, "OPERATION_LOOKUP");
    throw new C6BlockedError("banking.lookupOperation");
  }

  private async schedule(plan: PaymentPlan): Promise<C6Movement> {
    const { input, kind } = plan;
    const base: PaymentBase = {
      idempotencyKey: input.idempotencyKey,
      kind,
      sourceAccountId: input.sourceAccountId,
      amountCents: input.amountCents,
    };
    const amount = centsToReais(input.amountCents);
    const description = paglogDescription(
      await paglogReference(input.idempotencyKey),
      input.description,
    ).slice(0, MAX_PAYMENT_DESCRIPTION);
    const fingerprint = await sha256Hex(
      JSON.stringify([
        kind,
        input.sourceAccountId,
        input.amountCents.toString(),
        input.description ?? "",
        ...plan.fingerprintParts,
      ]),
    );

    // Login antes do diário: falha aqui não deixa chave presa sem nada enviado.
    await this.deps.client.authenticate();
    const claim = await this.deps.journal.claim(input.idempotencyKey, fingerprint);
    if (claim.state === "EXISTING") return await this.resume(base, fingerprint, claim);

    const decoded = await this.write("decode", {
      items: [{ content: plan.content, amount, description }],
    });
    if (decoded.kind === "uncertain") return this.unknown(base, decoded.reason);
    if (decoded.kind === "refused") return await this.reject(base, decoded.raw);

    const groupId = textAt(decoded.body?.group_id);
    if (!groupId) return this.unknown(base, "UNREADABLE_RESPONSE");

    const check = await this.waitDecode(groupId, plan);
    if (check.state === "refused") return await this.reject(base, check.raw, groupId);
    return await this.submit(base, groupId, check.itemId);
  }

  /** Daqui para a frente existe lote validado: uma tentativa só de submissão, nunca outra. */
  private async submit(base: PaymentBase, groupId: string, itemId: string): Promise<C6Movement> {
    const movement: C6SettledMovement = {
      ...base,
      status: "PROCESSING",
      externalId: externalIdOf(groupId, itemId),
      raw: {},
    };
    try {
      await this.deps.journal.settle(base.idempotencyKey, movement);
    } catch {
      return this.unknown(base, "CONNECTION_LOST");
    }

    const submitted = await this.write("submit", {
      group_id: groupId,
      uploader_name: this.deps.uploaderName,
    });
    if (submitted.kind === "uncertain") return this.unknown(base, submitted.reason);
    if (submitted.kind === "refused") {
      return await this.reject(base, submitted.raw, movement.externalId);
    }
    return movement;
  }

  /** A doc não diz se a validação é síncrona: espera um pouco e, sem READ_DATA, não submete. */
  private async waitDecode(groupId: string, plan: PaymentPlan): Promise<DecodeCheck> {
    for (let attempt = 1; attempt <= DECODE_ATTEMPTS; attempt += 1) {
      const items = await this.groupItems(groupId);
      if (items.kind === "refused") return { state: "refused", raw: items.raw };
      if (items.kind === "ok") {
        const check = this.checkDecoded(items.items, plan);
        if (check) return check;
      }
      if (attempt < DECODE_ATTEMPTS) await this.sleep(DECODE_WAIT_MS);
    }
    return { state: "refused", raw: { stage: "decode", reason: "item_not_ready" } };
  }

  /** Só READ_DATA do mesmo valor e produto vai à aprovação. Sem veredito ainda, devolve nada. */
  private checkDecoded(items: JsonObject[], plan: PaymentPlan): DecodeCheck | undefined {
    if (items.length === 0) return undefined;
    const refused = (reason: string, extra: JsonObject = {}): DecodeCheck => ({
      state: "refused",
      raw: { stage: "decode", reason, ...extra },
    });
    if (items.length > 1) return refused("unexpected_items");
    const [item] = items;
    const status = lookupIn(ITEM_STATUSES, item.status);
    if (status === "REJECTED") return refused("item_refused", itemRaw(item));
    const itemId = textAt(item.id);
    if (item.status !== "READ_DATA" || !itemId) return undefined;
    if (!itemAmountIs(item, plan.input.amountCents)) return refused("amount_mismatch");
    if (item.product_type !== undefined && item.product_type !== plan.productType) {
      return refused("product_mismatch");
    }
    return { state: "ready", itemId };
  }

  /**
   * Chave já usada nunca reenvia. Sem grupo guardado, nada a consultar. Com grupo, a resposta é o
   * status do item, e leitura que falha ou status fora da doc mantêm o que já se sabia.
   */
  private async resume(
    base: PaymentBase,
    fingerprint: string,
    claim: Extract<C6JournalClaim, { state: "EXISTING" }>,
  ): Promise<C6Movement> {
    if (claim.fingerprint !== fingerprint) {
      throw new BankingIdempotencyConflictError(base.idempotencyKey);
    }
    const stored = claim.movement;
    if (!stored) return this.unknown(base, "TIMEOUT");
    if (stored.status !== "PROCESSING") return stored;

    const ids = splitExternalId(stored.externalId);
    if (!ids) return stored;
    const [groupId, itemId] = ids;
    const items = await this.groupItems(groupId);
    if (items.kind !== "ok") return stored;
    const item = items.items.find((candidate) => candidate.id === itemId);
    const status = lookupIn(ITEM_STATUSES, item?.status);
    if (!item || !status || status === "PROCESSING") return stored;

    if (status === "REJECTED") return await this.reject(base, itemRaw(item), stored.externalId);
    if (!itemAmountIs(item, base.amountCents)) return stored;
    const completed: C6SettledMovement = {
      ...base,
      status: "COMPLETED",
      externalId: stored.externalId,
      raw: itemRaw(item),
    };
    await this.record(completed);
    return completed;
  }

  /**
   * Por sendOnce porque a doc marca Content-Type como obrigatório neste GET, e probe não o envia.
   * 404 não recusa: o grupo recém-criado pode ainda não aparecer.
   */
  private async groupItems(groupId: string): Promise<ItemsOutcome> {
    const { client } = this.deps;
    let sent: C6SendOutcome;
    try {
      sent = await client.sendOnce({
        method: "GET",
        path: `${PAYMENTS_PATH}/${encodeURIComponent(groupId)}/items`,
        headers: {
          Accept: "application/json",
          Authorization: `Bearer ${await client.authenticate()}`,
          "Content-Type": PAYMENTS_READ_CONTENT_TYPE,
        },
      });
    } catch {
      return { kind: "uncertain" };
    }
    if (sent.kind === "uncertain") return { kind: "uncertain" };
    const { status, text } = sent.response;
    if (status >= 200 && status < 300) {
      const items = itemsOf(text);
      return items ? { kind: "ok", items } : { kind: "uncertain" };
    }
    if (status !== 404 && FIRM_REFUSALS.has(status)) {
      return { kind: "refused", raw: { httpStatus: status } };
    }
    return { kind: "uncertain" };
  }

  private async reject(
    base: PaymentBase,
    raw: JsonObject,
    externalId?: string,
  ): Promise<C6SettledMovement> {
    const movement: C6SettledMovement = {
      ...base,
      status: "REJECTED",
      // A doc não lista motivos de recusa: mapear pelo texto seria adivinhar.
      rejectionReason: "PROVIDER_REJECTED",
      ...(externalId ? { externalId } : {}),
      raw,
    };
    await this.record(movement);
    return movement;
  }

  /** Falha ao gravar não muda a resposta, e a chave continua sem reenvio. */
  private async record(movement: C6SettledMovement): Promise<void> {
    try {
      await this.deps.journal.settle(movement.idempotencyKey, movement);
    } catch {
      // Sem resultado guardado, a próxima repetição volta a consultar ou devolve UNKNOWN.
    }
  }

  private unknown(base: PaymentBase, uncertainReason: BankingUncertainReason): C6Movement {
    return { ...base, status: "UNKNOWN", uncertainReason, raw: {} };
  }

  /** Depois do claim, qualquer falha de envio é incerteza, nunca exceção nem repetição. */
  private async write(endpoint: "decode" | "submit", body: JsonObject): Promise<WriteOutcome> {
    let outcome: C6Outcome;
    try {
      outcome = await this.deps.client.write("POST", `${PAYMENTS_PATH}/${endpoint}`, body);
    } catch {
      return { kind: "uncertain", reason: "CONNECTION_LOST" };
    }
    if (outcome.kind !== "rejected") return outcome;
    if (!FIRM_REFUSALS.has(outcome.httpStatus)) {
      return { kind: "uncertain", reason: "UNREADABLE_RESPONSE" };
    }
    const { httpStatus, message } = outcome;
    return {
      kind: "refused",
      raw: { httpStatus, ...(message ? { message: redactProviderMessage(message) } : {}) },
    };
  }

  /** A doc não valida titular de chave. Só chave CPF/CNPJ se compara sem chamar ninguém. */
  private async assertPixHolder(input: PixOutInput, pixKey: string): Promise<void> {
    const { holderTaxIdToken, keyType } = input.destination;
    if (!holderTaxIdToken) return;
    if (keyType !== "CPF" && keyType !== "CNPJ") {
      throw new C6BlockedError("banking.pixOut", "o C6 não valida o titular desta chave Pix");
    }
    const holder = (await this.deps.resolveToken(holderTaxIdToken)).replace(/\D/g, "");
    if (pixKey !== holder) throw new BankingInvalidRequestError("Chave Pix de outro titular.");
  }

  private assertOwnAccount(method: string, accountId: string): void {
    if (accountId !== this.deps.accountRef) {
      throw new C6BlockedError(
        `banking.${method}`,
        "a API fala só pela conta da credencial, sem campo de conta",
      );
    }
  }
}
