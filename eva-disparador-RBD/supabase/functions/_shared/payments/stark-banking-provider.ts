import {
  assertIdempotencyKey,
  assertMovementInput,
  BankingError,
  BankingIdempotencyConflictError,
  BankingInvalidRequestError,
  requireBankingCapability,
  type BankingAccount,
  type BankingBalance,
  type BankingCapability,
  type BankingConnection,
  type BankingMovement,
  type BankingMovementAccepted,
  type BankingMovementRejected,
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
import type {
  PaglogJournalClaim,
  PaglogMovementJournal,
  SettledMovement,
} from "./paglog-banking-provider.ts";
import { type JsonObject, objectAt, sha256Hex, textAt } from "./paglog-client.ts";
import {
  type StarkClient,
  type StarkOutcome,
  starkReference,
  StarkRejectedError,
  StarkResponseError,
} from "./stark-client.ts";
import { centsToStarkAmount, starkAmountToCents } from "./stark-money.ts";
import { StarkBlockedError } from "./stark-provider.ts";

// Adapter bancário da Stark: uma instância fala por UM workspace, o da credencial. Saldo, extrato e
// saída de outra conta são recusados antes do envio.
//
// Idempotência. A doc diz que `externalId` repetido em Transfer falha por duplicidade, mas não diz o
// código do erro nem devolve a transferência original. Então a chave vira três coisas:
// - `externalId`, a trava do lado da Stark;
// - uma tag, porque GET /transfer filtra por tag e não por externalId: é ela que responde o lookup;
// - uma linha no diário durável da EVA, a mesma da Paglog, que devolve o resultado e guarda a
//   impressão do pedido. Chave já usada nunca volta a ser enviada.
//
// Pix por chave: Transfer pede banco, agência e conta. A doc manda ler GET /dict-key/:id antes e
// aceita os campos cifrados dela direto na transferência.

/** Capacidades provadas pela doc. O resto fica de fora: ver cada método. */
export const STARK_BANKING_CAPABILITIES: readonly BankingCapability[] = [
  "BALANCE",
  "STATEMENT",
  "PIX_OUT",
  "OPERATION_LOOKUP",
];

/** `confirmed` aparece na lista de status sem sentido descrito: só `success` prova a conclusão. */
const ACCEPTED_STATUSES: Readonly<Record<string, BankingMovementAccepted["status"]>> = {
  created: "PROCESSING",
  processing: "PROCESSING",
  confirmed: "PROCESSING",
  success: "COMPLETED",
};

/** Falhou ou foi cancelada antes de processar: o dinheiro não ficou com o destino. */
const REJECTED_STATUSES: ReadonlySet<unknown> = new Set(["failed", "canceled"]);

const PIX_KEY_TYPES: Readonly<Record<PixKeyType, string>> = {
  CPF: "cpf",
  CNPJ: "cnpj",
  EMAIL: "email",
  PHONE: "phone",
  EVP: "evp",
};

const TRANSFER_RAW_FIELDS = ["id", "status", "amount", "fee", "externalId", "scheduled", "created"];
const STATEMENT_PAGE_SIZE = 100;

export type StarkMovementJournal = PaglogMovementJournal;

export interface StarkBankingDeps {
  connection: BankingConnection;
  client: StarkClient;
  /** Workspace da credencial. */
  workspaceId: string;
  journal: StarkMovementJournal;
  /** Devolve o valor real de um `keyToken` ou `taxIdToken`. */
  resolveToken: (token: string) => Promise<string>;
  now?: () => number;
}

/** Mais de uma transferência com a mesma tag: dinheiro pode ter saído duas vezes. */
export class StarkAmbiguousOperationError extends BankingError {
  constructor(readonly transferIds: string[]) {
    super("Mais de uma transferência da Stark com a mesma referência.");
  }
}

type MovementBase = Pick<
  BankingMovementAccepted,
  "idempotencyKey" | "kind" | "sourceAccountId" | "amountCents"
>;

const lookupIn = <T>(table: Readonly<Record<string, T>>, key: unknown): T | undefined =>
  typeof key === "string" && Object.hasOwn(table, key) ? table[key] : undefined;

function pickRaw(source: JsonObject, fields: readonly string[]): JsonObject {
  const raw: JsonObject = {};
  for (const field of fields) if (source[field] !== undefined) raw[field] = source[field];
  return raw;
}

const dateOnly = (value: string): string => {
  const date = value.slice(0, 10);
  if (!/^\d{4}-\d{2}-\d{2}$/.test(date)) {
    throw new BankingInvalidRequestError("Período do extrato precisa de data no formato ISO.");
  }
  return date;
};

function statementEntry(entry: unknown): BankingStatementEntry {
  const line = objectAt(entry);
  const externalId = textAt(line?.id);
  const occurredAt = textAt(line?.created);
  if (!line || !externalId || !occurredAt) {
    throw new StarkResponseError("Lançamento do extrato fora do formato documentado.");
  }
  const amount = starkAmountToCents(line.amount);
  const description = textAt(line.description);
  return {
    externalId,
    occurredAt,
    // Na doc, valor negativo é saída.
    direction: amount < 0n ? "DEBIT" : "CREDIT",
    amountCents: amount < 0n ? -amount : amount,
    ...(description ? { description } : {}),
  };
}

/** Status fora da doc lança erro: não vira resposta firme. */
function transferMovement(
  base: MovementBase,
  transfer: JsonObject,
): BankingMovementAccepted | BankingMovementRejected {
  const externalId = textAt(transfer.id);
  if (!externalId) throw new StarkResponseError("Transferência da Stark sem id.");
  const raw = pickRaw(transfer, TRANSFER_RAW_FIELDS);
  const status = lookupIn(ACCEPTED_STATUSES, transfer.status);
  if (status) return { ...base, status, externalId, raw };
  if (REJECTED_STATUSES.has(transfer.status)) {
    return {
      ...base,
      status: "REJECTED",
      externalId,
      // A doc não lista motivos: mapear pelo texto seria adivinhar.
      rejectionReason: "PROVIDER_REJECTED",
      raw,
    };
  }
  throw new StarkResponseError("Status de transferência não documentado pela Stark.");
}

const digitsOf = (value: string): string => value.replace(/\D/g, "");

/**
 * A DICT pode devolver o documento mascarado ("***.456.789-**"). Compara o que está visível: uma
 * diferença prova outro titular; igualdade na parte visível é o máximo que a API permite afirmar.
 */
function taxIdMatches(visible: string, taxId: string): boolean {
  const pattern = visible.replace(/[^\d*]/g, "");
  if (pattern.length !== taxId.length || !/\d/.test(pattern)) return false;
  return [...pattern].every((character, index) => character === "*" || character === taxId[index]);
}

export class StarkBankingProvider implements BankingProvider {
  readonly connection: BankingConnection;
  readonly capabilities: ReadonlySet<BankingCapability> = new Set(STARK_BANKING_CAPABILITIES);

  private readonly now: () => number;

  constructor(private readonly deps: StarkBankingDeps) {
    this.connection = deps.connection;
    this.now = deps.now ?? Date.now;
  }

  /** POST /workspace só aceita credencial de organização e não faz KYC de titular. */
  async openAccount(input: OpenBankingAccountInput): Promise<BankingAccount> {
    requireBankingCapability(
      this,
      input.holder.kind === "PF" ? "OPEN_ACCOUNT_PF" : "OPEN_ACCOUNT_PJ",
    );
    throw new StarkBlockedError("openAccount");
  }

  /** GET /workspace/:id traz status, mas não o tipo de titular que BankingAccount exige. */
  async getAccount(_externalAccountId: string): Promise<BankingAccount> {
    requireBankingCapability(this, "ACCOUNT_STATUS");
    throw new StarkBlockedError("getAccount");
  }

  async getBalance(externalAccountId: string): Promise<BankingBalance> {
    requireBankingCapability(this, "BALANCE");
    this.assertOwnWorkspace("getBalance", externalAccountId);
    const result = await this.deps.client.read("/balance");
    const balance = Array.isArray(result.balances) ? objectAt(result.balances[0]) : undefined;
    if (!balance || balance.currency !== "BRL") {
      throw new StarkResponseError("Saldo da Stark ilegível.");
    }
    return {
      externalAccountId,
      currency: "BRL",
      availableCents: starkAmountToCents(balance.amount),
      // A doc traz um único saldo, sem separar bloqueado.
      blockedCents: 0n,
      asOf: textAt(balance.updated) ?? new Date(this.now()).toISOString(),
    };
  }

  /** O extrato é GET /transaction, paginado. O cursor é opaco e repete os mesmos filtros. */
  async getStatement(input: BankingStatementInput): Promise<BankingStatementPage> {
    requireBankingCapability(this, "STATEMENT");
    this.assertOwnWorkspace("getStatement", input.externalAccountId);
    const query = new URLSearchParams({
      after: dateOnly(input.from),
      before: dateOnly(input.to),
      limit: String(STATEMENT_PAGE_SIZE),
      ...(input.cursor ? { cursor: input.cursor } : {}),
    });
    const result = await this.deps.client.read(`/transaction?${query}`);
    if (!Array.isArray(result.transactions)) {
      throw new StarkResponseError("Extrato da Stark ilegível.");
    }
    const nextCursor = textAt(result.cursor);
    return {
      items: result.transactions.map(statementEntry),
      ...(nextCursor ? { nextCursor } : {}),
    };
  }

  /**
   * A doc não oferece criar Transaction entre workspaces (o SDK marca como obsoleto), e Transfer
   * pede dados bancários que este contrato não traz.
   */
  async internalTransfer(_input: InternalTransferInput): Promise<BankingMovement> {
    requireBankingCapability(this, "INTERNAL_TRANSFER");
    throw new StarkBlockedError("internalTransfer");
  }

  async pixOut(input: PixOutInput): Promise<BankingMovement> {
    requireBankingCapability(this, "PIX_OUT");
    assertMovementInput(input);
    this.assertOwnWorkspace("pixOut", input.sourceAccountId);
    const { holderTaxIdToken } = input.destination;
    // Sem titular, a DICT diria só para quem o dinheiro iria, e ninguém conferiria.
    if (!holderTaxIdToken) {
      throw new BankingInvalidRequestError("Pix da Stark exige o titular da chave.");
    }
    const { client, journal } = this.deps;
    const base: MovementBase = {
      idempotencyKey: input.idempotencyKey,
      kind: "PIX_OUT",
      sourceAccountId: input.sourceAccountId,
      amountCents: input.amountCents,
    };
    const amount = centsToStarkAmount(input.amountCents);
    const pixKey = await this.deps.resolveToken(input.destination.keyToken);
    const fingerprint = await sha256Hex(
      JSON.stringify([
        "PIX_OUT",
        input.sourceAccountId,
        input.amountCents.toString(),
        input.description ?? "",
        input.destination.keyType,
        await sha256Hex(pixKey),
      ]),
    );

    // Credencial e DICT antes do diário: falha aqui não deixa chave presa sem nada enviado. Por isso
    // erro aqui é exceção, nunca REJECTED: numa repetição o movimento original pode ter concluído.
    await client.authenticate();
    const destination = await this.pixDestination(input, pixKey, holderTaxIdToken);

    const claim = await journal.claim(input.idempotencyKey, fingerprint);
    if (claim.state === "EXISTING") return await this.resume(base, fingerprint, claim);

    const reference = await starkReference(input.idempotencyKey);
    const outcome = await this.sendOnce({
      transfers: [
        {
          amount,
          ...destination,
          externalId: reference,
          tags: [reference],
          ...(input.description?.trim() ? { description: input.description.trim() } : {}),
        },
      ],
    });
    const movement = this.toMovement(outcome, base);
    if (movement.status !== "UNKNOWN") await this.record(movement);
    return movement;
  }

  /** Split da Stark divide Invoice e Boleto, não saldo. */
  async split(_input: BankingSplitInput): Promise<BankingMovement> {
    requireBankingCapability(this, "SPLIT");
    throw new StarkBlockedError("split");
  }

  /**
   * Busca pela tag da chave. NOT_FOUND não prova nada: a transferência pode ainda não aparecer.
   * Status fora da doc lança erro em vez de virar resultado firme. A reversão de uma transferência
   * paga existe só no log, e aqui ela continua COMPLETED.
   */
  async lookupOperation(idempotencyKey: string): Promise<BankingOperationLookup> {
    requireBankingCapability(this, "OPERATION_LOOKUP");
    assertIdempotencyKey(idempotencyKey);
    const reference = await starkReference(idempotencyKey);
    const result = await this.deps.client.read(`/transfer?tags=${reference}&limit=2`);
    if (!Array.isArray(result.transfers)) {
      throw new StarkResponseError("Lista de transferências da Stark ilegível.");
    }
    const transfers = (result.transfers as unknown[]).map(objectAt).filter((entry) => !!entry);
    const checkedAt = new Date(this.now()).toISOString();
    if (transfers.length === 0) return { state: "NOT_FOUND", checkedAt };
    if (transfers.length > 1) {
      throw new StarkAmbiguousOperationError(transfers.map((entry) => textAt(entry.id) ?? ""));
    }
    const [transfer] = transfers;
    return {
      state: "FOUND",
      movement: transferMovement(
        {
          idempotencyKey,
          kind: "PIX_OUT",
          sourceAccountId: this.deps.workspaceId,
          amountCents: starkAmountToCents(transfer.amount),
        },
        transfer,
      ),
    };
  }

  /** Campos da Transfer vindos da DICT. Nome, documento e conta nunca entram em `raw`. */
  private async pixDestination(
    input: PixOutInput,
    pixKey: string,
    holderTaxIdToken: string,
  ): Promise<JsonObject> {
    let key: JsonObject | undefined;
    try {
      const result = await this.deps.client.read(`/dict-key/${encodeURIComponent(pixKey)}`);
      key = objectAt(result.key);
    } catch (error) {
      if (error instanceof StarkRejectedError) {
        throw new BankingInvalidRequestError("Chave Pix não encontrada na Stark.");
      }
      throw error;
    }
    const ispb = textAt(key?.ispb);
    const branchCode = textAt(key?.branchCode);
    const accountNumber = textAt(key?.accountNumber);
    const name = textAt(key?.name);
    const keyTaxId = textAt(key?.taxId);
    const { keyType } = input.destination;
    if (
      !key ||
      key.status !== "registered" ||
      key.type !== PIX_KEY_TYPES[keyType] ||
      !ispb ||
      !/^\d{8}$/.test(ispb) ||
      !branchCode ||
      !accountNumber ||
      !name ||
      !keyTaxId
    ) {
      throw new BankingInvalidRequestError("Chave Pix sem conta utilizável na Stark.");
    }
    const holderTaxId = digitsOf(await this.deps.resolveToken(holderTaxIdToken));
    const keyIsTaxId = keyType === "CPF" || keyType === "CNPJ";
    if ((keyIsTaxId && digitsOf(pixKey) !== holderTaxId) || !taxIdMatches(keyTaxId, holderTaxId)) {
      throw new BankingInvalidRequestError("Chave Pix de outro titular.");
    }
    return {
      name,
      taxId: holderTaxId,
      // ISPB de 8 dígitos é o que faz a Transfer ser Pix, e não TED.
      bankCode: ispb,
      branchCode,
      accountNumber,
      ...(textAt(key.accountType) ? { accountType: key.accountType } : {}),
    };
  }

  /** Daqui em diante a chave está gasta: qualquer falha é incerteza, nunca exceção nem repetição. */
  private async sendOnce(body: JsonObject): Promise<StarkOutcome> {
    try {
      return await this.deps.client.write("POST", "/transfer", body);
    } catch {
      return { kind: "uncertain", reason: "CONNECTION_LOST" };
    }
  }

  private toMovement(outcome: StarkOutcome, base: MovementBase): BankingMovement {
    if (outcome.kind === "uncertain") return this.unknown(base, outcome.reason);
    if (outcome.kind === "rejected") {
      return {
        ...base,
        status: "REJECTED",
        rejectionReason: "PROVIDER_REJECTED",
        raw: { code: outcome.httpStatus, codes: outcome.codes, message: outcome.message ?? null },
      };
    }
    try {
      const transfers = outcome.result.transfers;
      const transfer = Array.isArray(transfers) ? objectAt(transfers[0]) : undefined;
      if (!transfer || starkAmountToCents(transfer.amount) !== base.amountCents) {
        return this.unknown(base, "UNREADABLE_RESPONSE");
      }
      return transferMovement(base, transfer);
    } catch {
      return this.unknown(base, "UNREADABLE_RESPONSE");
    }
  }

  /** Chave já usada nunca reenvia. Sem resultado guardado, só a consulta pode responder. */
  private async resume(
    base: MovementBase,
    fingerprint: string,
    claim: Extract<PaglogJournalClaim, { state: "EXISTING" }>,
  ): Promise<BankingMovement> {
    if (claim.fingerprint !== fingerprint) {
      throw new BankingIdempotencyConflictError(base.idempotencyKey);
    }
    if (claim.movement) return claim.movement;
    const lookup = await this.lookupOperation(base.idempotencyKey);
    if (lookup.state === "NOT_FOUND") return this.unknown(base, "TIMEOUT");
    await this.record(lookup.movement);
    return lookup.movement;
  }

  /** O dinheiro já andou: falha ao gravar não muda a resposta, e a chave continua sem reenvio. */
  private async record(movement: SettledMovement): Promise<void> {
    try {
      await this.deps.journal.settle(movement.idempotencyKey, movement);
    } catch {
      // Sem resultado guardado, a próxima repetição resolve pela consulta.
    }
  }

  private unknown(base: MovementBase, uncertainReason: BankingUncertainReason): BankingMovement {
    return { ...base, status: "UNKNOWN", uncertainReason, raw: {} };
  }

  private assertOwnWorkspace(method: string, accountId: string): void {
    if (accountId !== this.deps.workspaceId) {
      throw new StarkBlockedError(method, "a credencial fala por um workspace só");
    }
  }
}
