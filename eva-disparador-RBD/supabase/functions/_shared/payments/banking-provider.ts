// Contrato de provedor bancário da EVA: contas, saldo, extrato e saída de dinheiro.
//
// Separado de PaymentProvider (cobrança): lá a EVA pede para um terceiro cobrar; aqui ela controla
// contas e move saldo entre elas. Uma instância atende uma conexão (uma empresa em um provedor).
//
// Nenhuma API real foi entregue. Status, motivos e campos deste arquivo são vocabulário interno da
// EVA, não espelho de Paglog, Stark, InfinitePay ou C6. O adaptador de cada banco traduz a
// documentação oficial para cá, e o que o banco não oferecer fica fora de `capabilities`.
//
// Regras que todo adaptador cumpre:
// - Valor sempre em `bigint` de centavos, positivo, em BRL.
// - Todo movimento leva `idempotencyKey`, com escopo na conexão e compartilhada entre os tipos de
//   movimento. Mesma chave e mesmo pedido devolvem o mesmo resultado, sem mover dinheiro de novo;
//   mesma chave com pedido diferente lança BankingIdempotencyConflictError.
// - Chave REJECTED é definitiva: tentar de novo depois de corrigir a causa pede chave nova.
// - Timeout, conexão perdida ou resposta ilegível depois do envio NÃO são falha: o movimento volta
//   com status UNKNOWN, nunca como exceção. O dinheiro pode ter saído. Resolva por lookupOperation
//   ou repetindo o pedido com a MESMA chave; nunca com chave nova enquanto estiver UNKNOWN.
// - Lookup NOT_FOUND não prova que o movimento não aconteceu: o banco pode ainda não enxergá-lo.
// - Sem OPERATION_LOOKUP, o UNKNOWN só se resolve repetindo a mesma chave ou conferindo o extrato.

import type { MoneyCents } from "./payment-provider.ts";

export type BankingProviderCode = "paglog" | "stark" | "infinitepay" | "c6" | "fake";

export interface BankingConnection {
  empresaId: string;
  providerCode: BankingProviderCode;
  environment: "sandbox" | "production";
  /** Só o nome do segredo no Vault, nunca a chave. */
  credentialSecretName: string;
}

export const BANKING_CAPABILITIES = [
  "OPEN_ACCOUNT_PF",
  "OPEN_ACCOUNT_PJ",
  "ACCOUNT_STATUS",
  "BALANCE",
  "STATEMENT",
  "INTERNAL_TRANSFER",
  "PIX_OUT",
  "SPLIT",
  "OPERATION_LOOKUP",
] as const;

export type BankingCapability = (typeof BANKING_CAPABILITIES)[number];

export interface BankingAddress {
  street: string;
  number: string;
  complement?: string;
  district: string;
  city: string;
  state: string;
  postalCode: string;
}

/** Referência a um documento já guardado pela EVA. O tipo aceito depende de cada provedor. */
export interface KycDocumentRef {
  documentType: string;
  storageRef: string;
}

export interface BankingPersonHolder {
  kind: "PF";
  fullName: string;
  taxIdToken: string;
  birthDate: string;
  email?: string;
  phone?: string;
  address: BankingAddress;
}

export interface BankingCompanyRepresentative {
  fullName: string;
  taxIdToken: string;
  birthDate: string;
}

export interface BankingCompanyHolder {
  kind: "PJ";
  legalName: string;
  tradeName?: string;
  taxIdToken: string;
  email?: string;
  phone?: string;
  address: BankingAddress;
  representatives: BankingCompanyRepresentative[];
}

export type BankingHolder = BankingPersonHolder | BankingCompanyHolder;

export interface OpenBankingAccountInput {
  idempotencyKey: string;
  holder: BankingHolder;
  kycDocuments: KycDocumentRef[];
  metadata: Record<string, string>;
}

export type BankingAccountStatus = "PENDING_KYC" | "ACTIVE" | "REJECTED" | "BLOCKED" | "CLOSED";

export interface BankingAccount {
  externalAccountId: string;
  holderKind: BankingHolder["kind"];
  status: BankingAccountStatus;
  /** O que o provedor ainda pede para concluir o KYC, no texto dele. */
  pendingRequirements: string[];
  raw: Record<string, unknown>;
}

export interface BankingBalance {
  externalAccountId: string;
  currency: "BRL";
  availableCents: MoneyCents;
  blockedCents: MoneyCents;
  asOf: string;
}

export interface BankingStatementInput {
  externalAccountId: string;
  from: string;
  to: string;
  cursor?: string;
}

export interface BankingStatementEntry {
  externalId: string;
  occurredAt: string;
  direction: "CREDIT" | "DEBIT";
  /** Sempre positivo; o sinal está em `direction`. */
  amountCents: MoneyCents;
  description?: string;
  /** Preenchida quando o lançamento nasceu de um movimento da EVA. */
  idempotencyKey?: string;
}

export interface BankingStatementPage {
  items: BankingStatementEntry[];
  nextCursor?: string;
}

interface BankingMovementInputBase {
  idempotencyKey: string;
  sourceAccountId: string;
  amountCents: MoneyCents;
  description?: string;
  metadata: Record<string, string>;
}

/** Entre duas contas do mesmo provedor. */
export interface InternalTransferInput extends BankingMovementInputBase {
  destinationAccountId: string;
}

export type PixKeyType = "CPF" | "CNPJ" | "EMAIL" | "PHONE" | "EVP";

export interface PixOutInput extends BankingMovementInputBase {
  destination: {
    keyType: PixKeyType;
    keyToken: string;
    /** Quando informado, o adaptador recusa a saída se a chave for de outro titular. */
    holderTaxIdToken?: string;
  };
}

export interface BankingSplitAllocation {
  destinationAccountId: string;
  amountCents: MoneyCents;
}

/**
 * Divisão de saldo entre contas do mesmo provedor, tudo ou nada. Provedor que possa concluir só
 * parte das parcelas não declara SPLIT: a EVA usa transferências internas, uma chave por parcela.
 * A soma de `allocations` é igual a `amountCents`.
 */
export interface BankingSplitInput extends BankingMovementInputBase {
  allocations: BankingSplitAllocation[];
}

export type BankingMovementKind = "INTERNAL_TRANSFER" | "PIX_OUT" | "SPLIT";

export type BankingRejectionReason =
  | "INSUFFICIENT_FUNDS"
  | "ACCOUNT_NOT_ACTIVE"
  | "DESTINATION_NOT_FOUND"
  | "LIMIT_EXCEEDED"
  | "PROVIDER_REJECTED";

export type BankingUncertainReason = "TIMEOUT" | "CONNECTION_LOST" | "UNREADABLE_RESPONSE";

interface BankingMovementBase {
  idempotencyKey: string;
  kind: BankingMovementKind;
  sourceAccountId: string;
  amountCents: MoneyCents;
  raw: Record<string, unknown>;
}

export interface BankingMovementAccepted extends BankingMovementBase {
  status: "PROCESSING" | "COMPLETED" | "REVERSED";
  externalId: string;
}

export interface BankingMovementRejected extends BankingMovementBase {
  status: "REJECTED";
  externalId?: string;
  rejectionReason: BankingRejectionReason;
}

/** Sem confirmação do provedor. Não é falha: o dinheiro pode ter saído. */
export interface BankingMovementUnknown extends BankingMovementBase {
  status: "UNKNOWN";
  uncertainReason: BankingUncertainReason;
}

export type BankingMovement =
  | BankingMovementAccepted
  | BankingMovementRejected
  | BankingMovementUnknown;

export type BankingMovementStatus = BankingMovement["status"];

export type BankingOperationLookup =
  | { state: "FOUND"; movement: BankingMovementAccepted | BankingMovementRejected }
  | { state: "NOT_FOUND"; checkedAt: string };

export interface BankingProvider {
  readonly connection: BankingConnection;
  readonly capabilities: ReadonlySet<BankingCapability>;
  /** Repetir com a mesma chave depois de um timeout devolve a mesma conta, sem abrir outra. */
  openAccount(input: OpenBankingAccountInput): Promise<BankingAccount>;
  getAccount(externalAccountId: string): Promise<BankingAccount>;
  getBalance(externalAccountId: string): Promise<BankingBalance>;
  getStatement(input: BankingStatementInput): Promise<BankingStatementPage>;
  internalTransfer(input: InternalTransferInput): Promise<BankingMovement>;
  pixOut(input: PixOutInput): Promise<BankingMovement>;
  split(input: BankingSplitInput): Promise<BankingMovement>;
  /** Consulta pela chave da EVA: no timeout não existe id externo. Banco fora do ar lança erro. */
  lookupOperation(idempotencyKey: string): Promise<BankingOperationLookup>;
}

export class BankingError extends Error {
  readonly retryable: boolean = false;
  constructor(message: string) {
    super(message);
    this.name = new.target.name;
  }
}

/** Capacidade não declarada pelo provedor. Nada foi enviado. */
export class BankingCapabilityError extends BankingError {
  constructor(
    readonly providerCode: BankingProviderCode,
    readonly capability: BankingCapability,
  ) {
    super(`Provedor ${providerCode} não oferece ${capability}.`);
  }
}

/** Pedido inválido, recusado antes de ir ao provedor. */
export class BankingInvalidRequestError extends BankingError {}

export class BankingIdempotencyConflictError extends BankingError {
  constructor(readonly idempotencyKey: string) {
    super(`Chave de idempotência ${idempotencyKey} já usada em outro pedido.`);
  }
}

export class BankingAccountNotFoundError extends BankingError {
  constructor(readonly externalAccountId: string) {
    super(`Conta ${externalAccountId} não encontrada no provedor.`);
  }
}

/** Só para leitura e abertura de conta. Movimento sem resposta devolve UNKNOWN, não este erro. */
export class BankingUnavailableError extends BankingError {
  override readonly retryable = true;
}

export const supportsBankingCapability = (
  provider: Pick<BankingProvider, "capabilities">,
  capability: BankingCapability,
): boolean => provider.capabilities.has(capability);

export function requireBankingCapability(
  provider: Pick<BankingProvider, "capabilities" | "connection">,
  capability: BankingCapability,
): void {
  if (!supportsBankingCapability(provider, capability)) {
    throw new BankingCapabilityError(provider.connection.providerCode, capability);
  }
}

/** Resposta firme do provedor. PROCESSING e UNKNOWN ainda pedem consulta; COMPLETED pode reverter. */
export const isBankingMovementSettled = (status: BankingMovementStatus): boolean =>
  status === "COMPLETED" || status === "REJECTED" || status === "REVERSED";

export function assertIdempotencyKey(key: unknown): asserts key is string {
  if (typeof key !== "string" || key.trim() === "") {
    throw new BankingInvalidRequestError("Chave de idempotência obrigatória.");
  }
}

export function assertPositiveCents(amountCents: unknown): asserts amountCents is MoneyCents {
  if (typeof amountCents !== "bigint" || amountCents <= 0n) {
    throw new BankingInvalidRequestError("Valor deve ser bigint de centavos maior que zero.");
  }
}

export function assertMovementInput(input: BankingMovementInputBase): void {
  assertIdempotencyKey(input.idempotencyKey);
  assertPositiveCents(input.amountCents);
}

export function assertInternalTransferInput(input: InternalTransferInput): void {
  assertMovementInput(input);
  if (input.sourceAccountId === input.destinationAccountId) {
    throw new BankingInvalidRequestError("Origem e destino da transferência são a mesma conta.");
  }
}

export function assertSplitInput(input: BankingSplitInput): void {
  assertMovementInput(input);
  if (input.allocations.length === 0) {
    throw new BankingInvalidRequestError("Split precisa de ao menos uma parcela.");
  }
  const destinations = new Set<string>();
  let total = 0n;
  for (const allocation of input.allocations) {
    assertPositiveCents(allocation.amountCents);
    if (allocation.destinationAccountId === input.sourceAccountId) {
      throw new BankingInvalidRequestError("Split não pode voltar para a conta de origem.");
    }
    if (destinations.has(allocation.destinationAccountId)) {
      throw new BankingInvalidRequestError("Split com a mesma conta de destino repetida.");
    }
    destinations.add(allocation.destinationAccountId);
    total += allocation.amountCents;
  }
  if (total !== input.amountCents) {
    throw new BankingInvalidRequestError("Soma das parcelas difere do valor do split.");
  }
}
