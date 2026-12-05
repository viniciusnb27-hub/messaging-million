import {
  assertIdempotencyKey,
  assertInternalTransferInput,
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
  type PixOutInput,
} from "./banking-provider.ts";
import {
  type JsonObject,
  objectAt,
  type PaglogClient,
  paglogDescription,
  type PaglogOutcome,
  paglogReference,
  PaglogResponseError,
  sha256Hex,
  textAt,
} from "./paglog-client.ts";
import { centsToReais, reaisToCents } from "./paglog-money.ts";
import { PaglogBlockedError } from "./paglog-provider.ts";

// Adapter bancário da Paglog: uma instância fala por UMA carteira, a do login. A doc não diz como
// agir em nome de outra, então saldo, extrato e saída de outra conta são recusados antes do envio.
//
// A API não tem idempotência. O contrato pede que repetir a chave não mova dinheiro de novo, e
// nenhuma consulta prova isso: o extrato pode atrasar. Por isso todo movimento passa antes pelo
// diário durável da EVA, e uma chave já usada nunca volta a ser enviada.

const DAY_MS = 24 * 60 * 60 * 1000;
const DEFAULT_LOOKUP_WINDOW_DAYS = 30;

/** Capacidades provadas pela coleção. Abertura de conta fica de fora: ver openAccount. */
export const PAGLOG_BANKING_CAPABILITIES: readonly BankingCapability[] = [
  "BALANCE",
  "STATEMENT",
  "INTERNAL_TRANSFER",
  "PIX_OUT",
  "OPERATION_LOOKUP",
];

const STATEMENT_KINDS: Readonly<Record<string, BankingMovementKind>> = {
  PIX_OUT: "PIX_OUT",
  PIX_OUT_DISCOUNTED: "PIX_OUT",
  IMMEDIATE_TRANSFER: "INTERNAL_TRANSFER",
  SCHEDULED_DAY_TRANSFER: "INTERNAL_TRANSFER",
  SCHEDULED_DAY_TRANSFER_MANUAL: "INTERNAL_TRANSFER",
};

/** Só o que a doc mostra em transferência; falha de Pix não tem status documentado. */
const STATEMENT_STATUSES: Readonly<Record<string, BankingMovementAccepted["status"]>> = {
  PAID: "COMPLETED",
  CREATED: "PROCESSING",
  SCHEDULED: "PROCESSING",
};

export type SettledMovement = Exclude<BankingMovement, { status: "UNKNOWN" }>;

export type PaglogJournalClaim =
  | { state: "CLAIMED" }
  | { state: "EXISTING"; fingerprint: string; movement?: SettledMovement };

/** Diário durável dos movimentos, com escopo na conexão. Guarda hash do pedido, nunca a chave Pix. */
export interface PaglogMovementJournal {
  /** Atômico: só um chamador recebe CLAIMED para a mesma chave. */
  claim(idempotencyKey: string, fingerprint: string): Promise<PaglogJournalClaim>;
  settle(idempotencyKey: string, movement: SettledMovement): Promise<void>;
}

export interface PaglogBankingDeps {
  connection: BankingConnection;
  client: PaglogClient;
  /** Carteira do login. */
  walletId: string;
  journal: PaglogMovementJournal;
  /** Devolve o valor real de um `keyToken` ou `taxIdToken`. */
  resolveToken: (token: string) => Promise<string>;
  now?: () => number;
  lookupWindowDays?: number;
}

/** Mais de um lançamento com a mesma referência: dinheiro pode ter saído duas vezes. */
export class PaglogAmbiguousOperationError extends BankingError {
  constructor(readonly transferIds: string[]) {
    super("Mais de um lançamento da Paglog com a mesma referência.");
  }
}

interface MovementPlan {
  kind: BankingMovementKind;
  input: InternalTransferInput | PixOutInput;
  path: string;
  body: JsonObject;
  fingerprintParts: string[];
  read: (result: JsonObject, base: MovementBase) => BankingMovement;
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

function statementEntries(result: JsonObject): JsonObject[] {
  const entries = result.statement;
  if (!Array.isArray(entries) || !entries.every((entry) => objectAt(entry))) {
    throw new PaglogResponseError("Extrato da Paglog ilegível.");
  }
  return entries as JsonObject[];
}

const entryId = (entry: JsonObject): string | undefined =>
  textAt(entry.transfer_id) ?? textAt(entry.invoice_id);

function statementEntry(entry: JsonObject): BankingStatementEntry {
  const externalId = entryId(entry);
  const occurredAt = textAt(entry.datetime);
  const direction = entry.operation_type;
  const amountCents = reaisToCents(entry.value);
  if (
    !externalId ||
    !occurredAt ||
    (direction !== "CREDIT" && direction !== "DEBIT") ||
    amountCents < 0n
  ) {
    throw new PaglogResponseError("Lançamento do extrato fora do formato documentado.");
  }
  const description = textAt(entry.description);
  return {
    externalId,
    occurredAt,
    direction,
    amountCents,
    ...(description ? { description } : {}),
  };
}

export class PaglogBankingProvider implements BankingProvider {
  readonly connection: BankingConnection;
  readonly capabilities: ReadonlySet<BankingCapability> = new Set(PAGLOG_BANKING_CAPABILITIES);

  private readonly now: () => number;

  constructor(private readonly deps: PaglogBankingDeps) {
    this.connection = deps.connection;
    this.now = deps.now ?? Date.now;
  }

  /**
   * POST /user existe, mas não cumpre o contrato: pede senha e company_type que a entrada não traz,
   * repetir não devolve a mesma conta e não há como consultar a ativação.
   */
  async openAccount(input: OpenBankingAccountInput): Promise<BankingAccount> {
    requireBankingCapability(
      this,
      input.holder.kind === "PF" ? "OPEN_ACCOUNT_PF" : "OPEN_ACCOUNT_PJ",
    );
    throw new PaglogBlockedError("openAccount");
  }

  async getAccount(_externalAccountId: string): Promise<BankingAccount> {
    requireBankingCapability(this, "ACCOUNT_STATUS");
    throw new PaglogBlockedError("getAccount");
  }

  async getBalance(externalAccountId: string): Promise<BankingBalance> {
    requireBankingCapability(this, "BALANCE");
    this.assertOwnWallet("getBalance", externalAccountId);
    const result = await this.deps.client.read("/accounts/account_balance");
    return {
      externalAccountId,
      currency: "BRL",
      availableCents: reaisToCents(result.value),
      // A doc traz um único saldo, sem separar bloqueado.
      blockedCents: 0n,
      asOf: new Date(this.now()).toISOString(),
    };
  }

  /** Sem paginação na doc: a resposta é a página inteira, e cursor não tem significado. */
  async getStatement(input: BankingStatementInput): Promise<BankingStatementPage> {
    requireBankingCapability(this, "STATEMENT");
    this.assertOwnWallet("getStatement", input.externalAccountId);
    if (input.cursor) throw new BankingInvalidRequestError("Extrato da Paglog não tem cursor.");
    const entries = await this.statement(dateOnly(input.from), dateOnly(input.to));
    return { items: entries.map(statementEntry) };
  }

  /**
   * Sempre PROCESSING: `duedate` é o único formato documentado, e a doc não diz se a data de hoje
   * é imediata ou agendada. Quem confirma a conclusão é o extrato, por lookupOperation.
   */
  async internalTransfer(input: InternalTransferInput): Promise<BankingMovement> {
    requireBankingCapability(this, "INTERNAL_TRANSFER");
    assertInternalTransferInput(input);
    this.assertOwnWallet("internalTransfer", input.sourceAccountId);
    const reference = await paglogReference(input.idempotencyKey);
    return await this.move({
      kind: "INTERNAL_TRANSFER",
      input,
      path: "/transfer/",
      body: {
        value: centsToReais(input.amountCents),
        wallet_id: input.destinationAccountId,
        description: paglogDescription(reference, input.description),
        duedate: this.today(),
      },
      fingerprintParts: [input.destinationAccountId],
      read: (result, base) => {
        const externalId = textAt(result.transfer_id);
        if (!externalId) return this.unknown(base, "UNREADABLE_RESPONSE");
        const raw = pickRaw(result, ["transfer_id", "message"]);
        return { ...base, status: "PROCESSING", externalId, raw };
      },
    });
  }

  /** PROCESSING: o extrato da doc mostra Pix Out aceito ainda como CREATED. */
  async pixOut(input: PixOutInput): Promise<BankingMovement> {
    requireBankingCapability(this, "PIX_OUT");
    assertMovementInput(input);
    this.assertOwnWallet("pixOut", input.sourceAccountId);
    const pixKey = await this.deps.resolveToken(input.destination.keyToken);
    await this.assertPixHolder(input, pixKey);
    const reference = await paglogReference(input.idempotencyKey);
    return await this.move({
      kind: "PIX_OUT",
      input,
      path: "/transfer/pix",
      body: {
        value: centsToReais(input.amountCents),
        pix_address_key: pixKey,
        description: paglogDescription(reference, input.description),
      },
      fingerprintParts: [input.destination.keyType, await sha256Hex(pixKey)],
      read: (result, base) => {
        const details = objectAt(result.pix_details);
        const externalId = textAt(details?.transfer_id);
        if (!details || !externalId) return this.unknown(base, "UNREADABLE_RESPONSE");
        if (reaisToCents(details.value) !== input.amountCents) {
          return this.unknown(base, "UNREADABLE_RESPONSE");
        }
        const raw = pickRaw(details, ["transfer_id", "value", "created_at", "transfer_type"]);
        return { ...base, status: "PROCESSING", externalId, raw };
      },
    });
  }

  /** `split_invoice` divide cobrança, não saldo. Divisão de saldo vira transferências internas. */
  async split(_input: BankingSplitInput): Promise<BankingMovement> {
    requireBankingCapability(this, "SPLIT");
    throw new PaglogBlockedError("split");
  }

  /**
   * A API não busca por referência: varre o extrato da janela procurando a nossa no `description`.
   * NOT_FOUND não prova nada: o lançamento pode estar atrasado, fora da janela ou com a descrição
   * cortada. Status fora da doc lança erro em vez de virar resultado firme.
   */
  async lookupOperation(idempotencyKey: string): Promise<BankingOperationLookup> {
    requireBankingCapability(this, "OPERATION_LOOKUP");
    assertIdempotencyKey(idempotencyKey);
    const reference = await paglogReference(idempotencyKey);
    const window = this.deps.lookupWindowDays ?? DEFAULT_LOOKUP_WINDOW_DAYS;
    const entries = await this.statement(this.today(-window), this.today(1));
    const matches = entries.filter(
      (entry) =>
        entry.operation_type === "DEBIT" && textAt(entry.description)?.includes(reference) === true,
    );
    const checkedAt = new Date(this.now()).toISOString();
    if (matches.length === 0) return { state: "NOT_FOUND", checkedAt };

    const ids = [...new Set(matches.map((entry) => entryId(entry) ?? ""))];
    if (ids.length > 1) throw new PaglogAmbiguousOperationError(ids);
    return { state: "FOUND", movement: this.movementFromEntry(idempotencyKey, matches[0]) };
  }

  private movementFromEntry(idempotencyKey: string, entry: JsonObject): BankingMovementAccepted {
    const line = statementEntry(entry);
    const kind = lookupIn(STATEMENT_KINDS, entry.type);
    const status = lookupIn(STATEMENT_STATUSES, entry.status);
    if (!kind || !status) {
      throw new PaglogResponseError("Tipo ou status de lançamento não documentado pela Paglog.");
    }
    return {
      idempotencyKey,
      kind,
      status,
      externalId: line.externalId,
      sourceAccountId: textAt(entry.from_wallet) ?? this.deps.walletId,
      amountCents: line.amountCents,
      raw: pickRaw(entry, ["transfer_id", "type", "status", "datetime", "value", "fee_value"]),
    };
  }

  private async statement(after: string, before: string): Promise<JsonObject[]> {
    const query = `after=${encodeURIComponent(after)}&before=${encodeURIComponent(before)}`;
    return statementEntries(await this.deps.client.read(`/statement?${query}`));
  }

  private async move(plan: MovementPlan): Promise<BankingMovement> {
    const { client, journal } = this.deps;
    const { input, kind } = plan;
    const base: MovementBase = {
      idempotencyKey: input.idempotencyKey,
      kind,
      sourceAccountId: input.sourceAccountId,
      amountCents: input.amountCents,
    };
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
    await client.authenticate();
    const claim = await journal.claim(input.idempotencyKey, fingerprint);
    if (claim.state === "EXISTING") return await this.resume(base, fingerprint, claim);

    const movement = this.toMovement(await this.sendOnce(plan), plan, base);
    if (movement.status !== "UNKNOWN") await this.record(movement);
    return movement;
  }

  /** Daqui em diante a chave está gasta: qualquer falha é incerteza, nunca exceção nem repetição. */
  private async sendOnce(plan: MovementPlan): Promise<PaglogOutcome> {
    try {
      return await this.deps.client.write(plan.path, plan.body);
    } catch {
      return { kind: "uncertain", reason: "CONNECTION_LOST" };
    }
  }

  private toMovement(
    outcome: PaglogOutcome,
    plan: MovementPlan,
    base: MovementBase,
  ): BankingMovement {
    if (outcome.kind === "uncertain") return this.unknown(base, outcome.reason);
    if (outcome.kind === "rejected") {
      return {
        ...base,
        status: "REJECTED",
        // A doc não lista motivos de recusa: mapear pelo texto seria adivinhar.
        rejectionReason: "PROVIDER_REJECTED",
        raw: { code: outcome.httpStatus, message: outcome.message ?? null },
      };
    }
    try {
      return plan.read(outcome.result, base);
    } catch {
      return this.unknown(base, "UNREADABLE_RESPONSE");
    }
  }

  /** Chave já usada nunca reenvia. Sem resultado guardado, só o extrato pode responder. */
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
      // Sem resultado guardado, a próxima repetição resolve pelo extrato.
    }
  }

  private unknown(base: MovementBase, uncertainReason: BankingUncertainReason): BankingMovement {
    return { ...base, status: "UNKNOWN", uncertainReason, raw: {} };
  }

  /** A doc não valida titular de chave. Só chave CPF/CNPJ se compara sem chamar ninguém. */
  private async assertPixHolder(input: PixOutInput, pixKey: string): Promise<void> {
    const { holderTaxIdToken, keyType } = input.destination;
    if (!holderTaxIdToken) return;
    if (keyType !== "CPF" && keyType !== "CNPJ") {
      throw new PaglogBlockedError("pixOut", "a Paglog não valida o titular desta chave Pix");
    }
    const digits = (value: string) => value.replace(/\D/g, "");
    if (digits(pixKey) !== digits(await this.deps.resolveToken(holderTaxIdToken))) {
      throw new BankingInvalidRequestError("Chave Pix de outro titular.");
    }
  }

  private assertOwnWallet(method: string, accountId: string): void {
    if (accountId !== this.deps.walletId) {
      throw new PaglogBlockedError(method, "a doc não diz como agir em nome de outra carteira");
    }
  }

  /** Dia em Brasília. A doc não define fuso, e o extrato vem sem offset. */
  private today(offsetDays = 0): string {
    return new Intl.DateTimeFormat("en-CA", { timeZone: "America/Sao_Paulo" }).format(
      new Date(this.now() + offsetDays * DAY_MS),
    );
  }
}
