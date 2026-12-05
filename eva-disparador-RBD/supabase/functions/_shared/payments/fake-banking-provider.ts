// Provedor bancário falso, só para testes: guarda tudo em memória e nunca chama a rede.
// Não imita banco nenhum; cumpre o contrato de banking-provider.ts e simula timeout e queda.

import {
  assertIdempotencyKey,
  assertInternalTransferInput,
  assertMovementInput,
  assertSplitInput,
  BANKING_CAPABILITIES,
  BankingAccountNotFoundError,
  BankingIdempotencyConflictError,
  BankingInvalidRequestError,
  BankingUnavailableError,
  requireBankingCapability,
  type BankingAccount,
  type BankingAccountStatus,
  type BankingBalance,
  type BankingCapability,
  type BankingConnection,
  type BankingHolder,
  type BankingMovement,
  type BankingMovementAccepted,
  type BankingMovementKind,
  type BankingMovementRejected,
  type BankingOperationLookup,
  type BankingProvider,
  type BankingRejectionReason,
  type BankingSplitInput,
  type BankingStatementEntry,
  type BankingStatementInput,
  type BankingStatementPage,
  type InternalTransferInput,
  type OpenBankingAccountInput,
  type PixOutInput,
} from "./banking-provider.ts";
import type { MoneyCents } from "./payment-provider.ts";

/** BEFORE_APPLY: o pedido não chegou ao banco. AFTER_APPLY: o banco executou e a resposta se perdeu. */
export type FakeBankingTimeout = "BEFORE_APPLY" | "AFTER_APPLY";

export interface FakeBankingProviderOptions {
  connection?: Partial<BankingConnection>;
  capabilities?: readonly BankingCapability[];
}

interface FakeAccount {
  externalAccountId: string;
  holderKind: BankingHolder["kind"];
  status: BankingAccountStatus;
  availableCents: MoneyCents;
  statement: BankingStatementEntry[];
}

type SettledMovement = BankingMovementAccepted | BankingMovementRejected;

interface MovementPlan {
  kind: BankingMovementKind;
  input: InternalTransferInput | PixOutInput | BankingSplitInput;
  credits: { accountId: string; amountCents: MoneyCents }[];
}

function canonical(value: unknown): string {
  if (typeof value === "bigint") return `${value}n`;
  if (Array.isArray(value)) return `[${value.map(canonical).join(",")}]`;
  if (value !== null && typeof value === "object") {
    const entries = Object.entries(value)
      .filter(([, item]) => item !== undefined)
      .sort(([a], [b]) => (a < b ? -1 : 1))
      .map(([key, item]) => `${JSON.stringify(key)}:${canonical(item)}`);
    return `{${entries.join(",")}}`;
  }
  return JSON.stringify(value);
}

function fingerprint(kind: string, input: { idempotencyKey: string }): string {
  const { idempotencyKey: _key, ...request } = input;
  return `${kind}:${canonical(request)}`;
}

export class FakeBankingProvider implements BankingProvider {
  readonly connection: BankingConnection;
  readonly capabilities: ReadonlySet<BankingCapability>;

  private readonly accounts = new Map<string, FakeAccount>();
  private readonly openings = new Map<string, { fingerprint: string; accountId: string }>();
  private readonly movements = new Map<
    string,
    { fingerprint: string; movement: SettledMovement }
  >();
  private nextTimeout?: FakeBankingTimeout;
  private lookupDown = false;
  private sequence = 0;

  constructor(options: FakeBankingProviderOptions = {}) {
    this.connection = {
      empresaId: "fake-empresa",
      providerCode: "fake",
      environment: "sandbox",
      credentialSecretName: "fake-banking-secret",
      ...options.connection,
    };
    this.capabilities = new Set(options.capabilities ?? BANKING_CAPABILITIES);
  }

  /** Cria conta pronta para o teste, sem passar por KYC. */
  seedAccount(input: { balanceCents?: MoneyCents; status?: BankingAccountStatus } = {}): string {
    const account = this.addAccount("PF", input.status ?? "ACTIVE");
    account.availableCents = input.balanceCents ?? 0n;
    return account.externalAccountId;
  }

  deposit(accountId: string, amountCents: MoneyCents): void {
    this.account(accountId).availableCents += amountCents;
  }

  setAccountStatus(accountId: string, status: BankingAccountStatus): void {
    this.account(accountId).status = status;
  }

  /** O próximo movimento perde a resposta e volta UNKNOWN. */
  simulateTimeout(timeout: FakeBankingTimeout): void {
    this.nextTimeout = timeout;
  }

  /** A próxima consulta de operação encontra o provedor fora do ar. */
  simulateLookupDown(): void {
    this.lookupDown = true;
  }

  async openAccount(input: OpenBankingAccountInput): Promise<BankingAccount> {
    requireBankingCapability(
      this,
      input.holder.kind === "PF" ? "OPEN_ACCOUNT_PF" : "OPEN_ACCOUNT_PJ",
    );
    assertIdempotencyKey(input.idempotencyKey);
    if (input.holder.kind === "PJ" && input.holder.representatives.length === 0) {
      throw new BankingInvalidRequestError("Conta PJ precisa de representante.");
    }

    const requestFingerprint = fingerprint("OPEN_ACCOUNT", input);
    const opening = this.openings.get(input.idempotencyKey);
    if (opening) {
      if (opening.fingerprint !== requestFingerprint) {
        throw new BankingIdempotencyConflictError(input.idempotencyKey);
      }
      return this.toBankingAccount(this.account(opening.accountId));
    }

    const account = this.addAccount(input.holder.kind, "PENDING_KYC");
    this.openings.set(input.idempotencyKey, {
      fingerprint: requestFingerprint,
      accountId: account.externalAccountId,
    });
    return this.toBankingAccount(account);
  }

  async getAccount(externalAccountId: string): Promise<BankingAccount> {
    requireBankingCapability(this, "ACCOUNT_STATUS");
    return this.toBankingAccount(this.account(externalAccountId));
  }

  async getBalance(externalAccountId: string): Promise<BankingBalance> {
    requireBankingCapability(this, "BALANCE");
    return {
      externalAccountId,
      currency: "BRL",
      availableCents: this.account(externalAccountId).availableCents,
      blockedCents: 0n,
      asOf: new Date().toISOString(),
    };
  }

  async getStatement(input: BankingStatementInput): Promise<BankingStatementPage> {
    requireBankingCapability(this, "STATEMENT");
    const from = Date.parse(input.from);
    const to = Date.parse(input.to);
    const items = this.account(input.externalAccountId).statement.filter((entry) => {
      const occurredAt = Date.parse(entry.occurredAt);
      return occurredAt >= from && occurredAt <= to;
    });
    return { items: structuredClone(items) };
  }

  async internalTransfer(input: InternalTransferInput): Promise<BankingMovement> {
    requireBankingCapability(this, "INTERNAL_TRANSFER");
    assertInternalTransferInput(input);
    return this.execute({
      kind: "INTERNAL_TRANSFER",
      input,
      credits: [{ accountId: input.destinationAccountId, amountCents: input.amountCents }],
    });
  }

  async pixOut(input: PixOutInput): Promise<BankingMovement> {
    requireBankingCapability(this, "PIX_OUT");
    assertMovementInput(input);
    return this.execute({ kind: "PIX_OUT", input, credits: [] });
  }

  async split(input: BankingSplitInput): Promise<BankingMovement> {
    requireBankingCapability(this, "SPLIT");
    assertSplitInput(input);
    return this.execute({
      kind: "SPLIT",
      input,
      credits: input.allocations.map((allocation) => ({
        accountId: allocation.destinationAccountId,
        amountCents: allocation.amountCents,
      })),
    });
  }

  async lookupOperation(idempotencyKey: string): Promise<BankingOperationLookup> {
    requireBankingCapability(this, "OPERATION_LOOKUP");
    assertIdempotencyKey(idempotencyKey);
    if (this.lookupDown) {
      this.lookupDown = false;
      throw new BankingUnavailableError("Provedor fora do ar na consulta da operação.");
    }
    const record = this.movements.get(idempotencyKey);
    return record
      ? { state: "FOUND", movement: structuredClone(record.movement) }
      : { state: "NOT_FOUND", checkedAt: new Date().toISOString() };
  }

  // Sem await de propósito: o corpo roda inteiro, como a transação atômica do banco.
  private execute(plan: MovementPlan): BankingMovement {
    const { input, kind } = plan;
    const requestFingerprint = fingerprint(kind, input);
    const existing = this.movements.get(input.idempotencyKey);
    if (existing) {
      if (existing.fingerprint !== requestFingerprint) {
        throw new BankingIdempotencyConflictError(input.idempotencyKey);
      }
      return structuredClone(existing.movement);
    }

    const timeout = this.nextTimeout;
    this.nextTimeout = undefined;
    if (timeout === "BEFORE_APPLY") return this.unknownMovement(plan);

    const movement = this.apply(plan);
    this.movements.set(input.idempotencyKey, { fingerprint: requestFingerprint, movement });
    return timeout === "AFTER_APPLY" ? this.unknownMovement(plan) : structuredClone(movement);
  }

  private apply(plan: MovementPlan): SettledMovement {
    const refusal = this.refusalOf(plan);
    if (refusal)
      return { ...this.movementBase(plan), status: "REJECTED", rejectionReason: refusal };

    const { input } = plan;
    const externalId = this.nextId("op");
    const occurredAt = new Date().toISOString();
    const source = this.account(input.sourceAccountId);
    source.availableCents -= input.amountCents;
    source.statement.push({
      externalId: `${externalId}:debit`,
      occurredAt,
      direction: "DEBIT",
      amountCents: input.amountCents,
      description: input.description,
      idempotencyKey: input.idempotencyKey,
    });
    for (const credit of plan.credits) {
      const destination = this.account(credit.accountId);
      destination.availableCents += credit.amountCents;
      destination.statement.push({
        externalId: `${externalId}:credit:${credit.accountId}`,
        occurredAt,
        direction: "CREDIT",
        amountCents: credit.amountCents,
        description: input.description,
        idempotencyKey: input.idempotencyKey,
      });
    }
    return { ...this.movementBase(plan), status: "COMPLETED", externalId };
  }

  private refusalOf(plan: MovementPlan): BankingRejectionReason | undefined {
    const source = this.accounts.get(plan.input.sourceAccountId);
    if (source?.status !== "ACTIVE") return "ACCOUNT_NOT_ACTIVE";
    for (const credit of plan.credits) {
      const destination = this.accounts.get(credit.accountId);
      if (!destination) return "DESTINATION_NOT_FOUND";
      if (destination.status !== "ACTIVE") return "ACCOUNT_NOT_ACTIVE";
    }
    return source.availableCents < plan.input.amountCents ? "INSUFFICIENT_FUNDS" : undefined;
  }

  private movementBase(plan: MovementPlan) {
    return {
      idempotencyKey: plan.input.idempotencyKey,
      kind: plan.kind,
      sourceAccountId: plan.input.sourceAccountId,
      amountCents: plan.input.amountCents,
      raw: {},
    };
  }

  private unknownMovement(plan: MovementPlan): BankingMovement {
    return { ...this.movementBase(plan), status: "UNKNOWN", uncertainReason: "TIMEOUT" };
  }

  private addAccount(holderKind: BankingHolder["kind"], status: BankingAccountStatus): FakeAccount {
    const account: FakeAccount = {
      externalAccountId: this.nextId("account"),
      holderKind,
      status,
      availableCents: 0n,
      statement: [],
    };
    this.accounts.set(account.externalAccountId, account);
    return account;
  }

  private account(externalAccountId: string): FakeAccount {
    const account = this.accounts.get(externalAccountId);
    if (!account) throw new BankingAccountNotFoundError(externalAccountId);
    return account;
  }

  private toBankingAccount(account: FakeAccount): BankingAccount {
    return {
      externalAccountId: account.externalAccountId,
      holderKind: account.holderKind,
      status: account.status,
      pendingRequirements: [],
      raw: {},
    };
  }

  private nextId(prefix: string): string {
    this.sequence += 1;
    return `fake_${prefix}_${this.sequence}`;
  }
}
