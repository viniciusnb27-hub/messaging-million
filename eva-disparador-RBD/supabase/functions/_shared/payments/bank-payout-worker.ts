import { logFailure } from "../failure-log.ts";
import { createBankMovementJournal } from "./bank-movement-journal.ts";
import {
  BankingCapabilityError,
  BankingIdempotencyConflictError,
  BankingInvalidRequestError,
  type BankingMovement,
  type BankingOperationLookup,
  type BankingProvider,
  type PixKeyType,
} from "./banking-provider.ts";
import { PaglogAmbiguousOperationError, PaglogBankingProvider } from "./paglog-banking-provider.ts";
import { objectAt, textAt } from "./paglog-client.ts";
import { type BankRpcClient, openPaglogConnection } from "./paglog-connection.ts";
import { PaglogBlockedError } from "./paglog-provider.ts";
import { StarkAmbiguousOperationError, StarkBankingProvider } from "./stark-banking-provider.ts";
import { openStarkConnection } from "./stark-connection.ts";
import { StarkBlockedError } from "./stark-provider.ts";

// Executor das ordens aprovadas: da conta da empresa para a do vendedor, pelo banco de cada conta.
// A Paglog paga por transferência interna, de carteira para carteira. A Stark paga por Pix (PIX_OUT):
// ela não tem transferência entre contas.
//
// O C6 NÃO entra neste executor e não deve entrar: a API dele só agenda o pagamento, e uma pessoa
// aprova no web banking. Aqui 'paid' exige prova de conclusão, e o agendamento não é conclusão.
//
// Regras, nesta ordem de importância:
// - Uma ordem é enviada no máximo uma vez. A ordem só entra em envio depois do login, uma por vez, e
//   qualquer dúvida depois disso vira 'uncertain'. Nada aqui reenvia.
// - 'paid' exige prova: COMPLETED do banco. Transferência aceita volta PROCESSING e fica 'uncertain'
//   até o extrato confirmar.
// - 'failed' exige recusa firme do banco, ou erro de quem nem chegou a enviar. A próxima tentativa é
//   outra ordem, com outra chave.
// - 'uncertain' só se resolve por lookupOperation. Ambiguidade, e prazo vencido sem resposta, travam a
//   ordem à espera de pessoa: a reconciliação não a consulta mais.
// - Recusa do banco para a conta nesta execução: a doc não lista motivos, então a falta de saldo não
//   se distingue das outras recusas, e seguir queimaria as próximas ordens pelo mesmo motivo.
// - Antes das contas repete o que falhou na ponte: a falha aberta segura o pagamento da comissão.
//   Depois delas marca o que venceu por tempo, mesmo que nenhuma conta tenha aberto: a última consulta
//   vem antes, e o prazo não depende de conexão.

const FUNCTION_NAME = "eva-bank-payout-worker";
const MAX_SENDS_PER_RUN = 10;
const MAX_RECONCILED_PER_SCOPE = 10;
/** Cada envio espera até 15 s: parar de pegar ordens aqui mantém a execução abaixo de 150 s. */
const RUN_BUDGET_MS = 90_000;
const REVIEW_AFTER_MS = 72 * 60 * 60 * 1000;
const BRIDGE_RETRY_LIMIT = 100;

export type BankPayoutWorkerReceipt = {
  scopes: number;
  scopeErrors: number;
  claimed: number;
  paid: number;
  failed: number;
  uncertain: number;
  needsReview: number;
  recordErrors: number;
  overdueMarked: number;
  bridgeFailuresOpen: number;
};

interface Scope {
  empresaId: string;
  environment: "sandbox" | "production";
  sourceAccountId: string;
  sourceWalletId: string;
}

interface OpenOrder {
  payoutId: string;
  idempotencyKey: string;
  amountCents: bigint;
  providerPayoutId?: string;
  processingStartedAt: string;
}

interface ClaimedOrder extends OpenOrder {
  destinationWalletId: string;
}

type Decision =
  | { status: "paid"; providerPayoutId: string; providerStatus: string }
  | { status: "failed"; providerStatus: string; failureCode: string; failureReason: string }
  | { status: "uncertain"; providerPayoutId?: string; providerStatus: string }
  | {
      status: "review";
      providerPayoutId?: string;
      providerStatus: string;
      failureCode: string;
      failureReason: string;
    };

const review = (
  failureCode: string,
  failureReason: string,
  providerStatus: string,
  providerPayoutId?: string,
): Decision => ({
  status: "review",
  failureCode,
  failureReason,
  providerStatus,
  ...(providerPayoutId ? { providerPayoutId } : {}),
});

function readOpenOrder(value: unknown): OpenOrder {
  const row = objectAt(value);
  const payoutId = textAt(row?.payoutId);
  const idempotencyKey = textAt(row?.idempotencyKey);
  const amount = textAt(row?.amountCents);
  const processingStartedAt = textAt(row?.processingStartedAt);
  if (!payoutId || !idempotencyKey || !amount || !/^\d+$/.test(amount) || !processingStartedAt) {
    throw new Error("bank_payout_order_unreadable");
  }
  const providerPayoutId = textAt(row?.providerPayoutId);
  return {
    payoutId,
    idempotencyKey,
    amountCents: BigInt(amount),
    processingStartedAt,
    ...(providerPayoutId ? { providerPayoutId } : {}),
  };
}

function readScope(value: unknown): Scope {
  const row = objectAt(value);
  const empresaId = textAt(row?.empresaId);
  const environment = row?.environment;
  const sourceAccountId = textAt(row?.sourceAccountId);
  const sourceWalletId = textAt(row?.sourceWalletId);
  if (
    !empresaId ||
    (environment !== "sandbox" && environment !== "production") ||
    !sourceAccountId ||
    !sourceWalletId
  ) {
    throw new Error("bank_payout_scope_unreadable");
  }
  return { empresaId, environment, sourceAccountId, sourceWalletId };
}

/** Resposta do envio. COMPLETED é a única prova de pagamento; REVERSED pede pessoa. */
export function decideMovement(movement: BankingMovement): Decision {
  switch (movement.status) {
    case "COMPLETED":
      return {
        status: "paid",
        providerPayoutId: movement.externalId,
        providerStatus: movement.status,
      };
    case "REJECTED":
      return movement.rejectionReason === "INSUFFICIENT_FUNDS"
        ? {
            status: "failed",
            providerStatus: movement.status,
            failureCode: "bank_insufficient_funds",
            failureReason: "A conta da empresa não tem saldo. Nenhum dinheiro saiu.",
          }
        : {
            status: "failed",
            providerStatus: movement.status,
            failureCode: "bank_rejected",
            failureReason: "O banco recusou a transferência. Nenhum dinheiro saiu.",
          };
    case "PROCESSING":
      return {
        status: "uncertain",
        providerPayoutId: movement.externalId,
        providerStatus: movement.status,
      };
    case "REVERSED":
      return review(
        "bank_movement_reversed",
        "O banco informou estorno desta transferência. Confira o extrato.",
        movement.status,
        movement.externalId,
      );
    case "UNKNOWN":
      return { status: "uncertain", providerStatus: `UNKNOWN:${movement.uncertainReason}` };
  }
}

function expired(order: OpenOrder, nowMs: number): boolean {
  return nowMs - Date.parse(order.processingStartedAt) >= REVIEW_AFTER_MS;
}

/** Sem resposta firme: segue na fila até o prazo; depois, pessoa confere o extrato. */
function waitOrReview(
  order: OpenOrder,
  nowMs: number,
  providerStatus: string,
  providerPayoutId?: string,
): Decision {
  if (expired(order, nowMs)) {
    return review(
      "bank_lookup_expired",
      "O banco não confirmou esta transferência no prazo. Confira o extrato antes de decidir.",
      providerStatus,
      providerPayoutId ?? order.providerPayoutId,
    );
  }
  const id = providerPayoutId ?? order.providerPayoutId;
  return { status: "uncertain", providerStatus, ...(id ? { providerPayoutId: id } : {}) };
}

/** O lançamento achado precisa ser o desta ordem em tudo o que o extrato mostra. */
export function decideLookup(
  order: OpenOrder,
  lookup: BankingOperationLookup,
  walletId: string,
  nowMs: number,
  expectedKind: BankingMovement["kind"] = "INTERNAL_TRANSFER",
): Decision {
  if (lookup.state === "NOT_FOUND") return waitOrReview(order, nowMs, "LOOKUP_NOT_FOUND");
  const { movement } = lookup;
  if (movement.status === "REJECTED") return decideMovement(movement);
  if (
    movement.kind !== expectedKind ||
    movement.amountCents !== order.amountCents ||
    movement.sourceAccountId !== walletId ||
    (order.providerPayoutId !== undefined && movement.externalId !== order.providerPayoutId)
  ) {
    return review(
      "bank_lookup_mismatch",
      "O lançamento do extrato não bate com esta ordem. Confira antes de decidir.",
      `LOOKUP_${movement.status}`,
      order.providerPayoutId,
    );
  }
  if (movement.status === "PROCESSING") {
    return waitOrReview(order, nowMs, "PROCESSING", movement.externalId);
  }
  return decideMovement(movement);
}

type BankJournal = ReturnType<typeof createBankMovementJournal>;

/** Conta aberta num banco, já conferida contra a conta de origem da ordem. */
interface OpenedRail {
  bank: BankingProvider;
  journal: BankJournal;
  /** Tipo de movimento que este banco usa: a consulta recusa qualquer outro. */
  movementKind: BankingMovement["kind"];
  /** Sem ela a conta só reconcilia: ordem nenhuma é pega, porque não haveria como enviá-la. */
  send?: (scope: Scope, order: ClaimedOrder) => Promise<BankingMovement>;
}

export interface PayoutRail {
  open(service: BankRpcClient, scope: Scope): Promise<OpenedRail>;
}

/** Destino de um Pix, com os valores abertos: só em memória, durante o envio. */
export interface PayoutPixDestination {
  keyType: PixKeyType;
  key: string;
  /** Obrigatório: o banco recusa a saída se a chave for de outro titular. */
  holderTaxId: string;
}

export type PayoutPixResolver = (
  service: BankRpcClient,
  order: { payoutId: string },
) => Promise<PayoutPixDestination>;

const paglogRail: PayoutRail = {
  async open(service, scope) {
    const { client, walletId, connection } = await openPaglogConnection(service, {
      empresaId: scope.empresaId,
      environment: scope.environment,
    });
    // A credencial fala por uma carteira só: conta de origem diferente não movimenta nada.
    if (walletId !== scope.sourceWalletId) throw new Error("bank_source_wallet_mismatch");
    // Login antes de pegar ordem: credencial ruim deixa a ordem 'approved', não 'uncertain'.
    await client.authenticate();
    const journal = createBankMovementJournal(service, connection);
    const bank = new PaglogBankingProvider({
      connection,
      client,
      walletId,
      journal,
      resolveToken: async () => {
        throw new BankingInvalidRequestError("Este executor não usa chave Pix.");
      },
    });
    return {
      bank,
      journal,
      movementKind: "INTERNAL_TRANSFER",
      send: async (source, order) => {
        if (!order.destinationWalletId) {
          throw new BankingInvalidRequestError("Ordem sem carteira de destino.");
        }
        return await bank.internalTransfer({
          idempotencyKey: order.idempotencyKey,
          sourceAccountId: source.sourceWalletId,
          destinationAccountId: order.destinationWalletId,
          amountCents: order.amountCents,
          metadata: { payoutId: order.payoutId },
        });
      },
    };
  },
};

/**
 * Sem `resolvePix` a Stark só reconcilia. A chave Pix do vendedor fica no Vault e nenhuma RPC a
 * entrega a este executor, e eva_bank_payout_claim devolve só a carteira: inventar destino a partir
 * dela mandaria dinheiro para quem não foi aprovado.
 */
export function starkPayoutRail(resolvePix?: PayoutPixResolver): PayoutRail {
  return {
    async open(service, scope) {
      const { client, workspaceId, connection } = await openStarkConnection(service, {
        empresaId: scope.empresaId,
        environment: scope.environment,
      });
      if (workspaceId !== scope.sourceWalletId) throw new Error("bank_source_wallet_mismatch");
      // Chave lida antes de pegar ordem: credencial ruim deixa a ordem 'approved'.
      await client.authenticate();
      const journal = createBankMovementJournal(service, connection);
      const tokens = new Map<string, string>();
      const bank = new StarkBankingProvider({
        connection,
        client,
        workspaceId,
        journal,
        resolveToken: async (token) => {
          const value = tokens.get(token);
          if (value === undefined) throw new BankingInvalidRequestError("Token desconhecido.");
          return value;
        },
      });
      const opened: OpenedRail = { bank, journal, movementKind: "PIX_OUT" };
      if (!resolvePix) return opened;
      return {
        ...opened,
        send: async (source, order) => {
          const { keyType, key, holderTaxId } = await resolvePix(service, order);
          if (!holderTaxId) throw new BankingInvalidRequestError("Pix sem titular da chave.");
          const keyToken = `pix:${order.payoutId}`;
          const holderTaxIdToken = `holder:${order.payoutId}`;
          tokens.set(keyToken, key);
          tokens.set(holderTaxIdToken, holderTaxId);
          try {
            return await bank.pixOut({
              idempotencyKey: order.idempotencyKey,
              sourceAccountId: source.sourceWalletId,
              amountCents: order.amountCents,
              destination: { keyType, keyToken, holderTaxIdToken },
              metadata: { payoutId: order.payoutId },
            });
          } finally {
            tokens.delete(keyToken);
            tokens.delete(holderTaxIdToken);
          }
        },
      };
    },
  };
}

/** Só banco que conclui o pagamento sozinho entra aqui: o C6 fica de fora, ver o topo do arquivo. */
export const PAYOUT_RAILS: Readonly<Record<string, PayoutRail>> = {
  paglog: paglogRail,
  stark: starkPayoutRail(),
};

class ScopeRun {
  constructor(
    private readonly service: BankRpcClient,
    private readonly scope: Scope,
    private readonly rail: OpenedRail,
    private readonly receipt: BankPayoutWorkerReceipt,
    private readonly hasTime: () => boolean,
  ) {}

  get canSend(): boolean {
    return this.rail.send !== undefined;
  }

  async reconcile(): Promise<void> {
    const { data, error } = await this.service.rpc("eva_bank_payout_reconcile_list", {
      p_source_account_id: this.scope.sourceAccountId,
      p_limit: MAX_RECONCILED_PER_SCOPE,
    });
    if (error || !Array.isArray(data)) throw new Error("bank_payout_reconcile_unavailable");
    for (const row of data) {
      if (!this.hasTime()) return;
      const order = readOpenOrder(row);
      await this.record(order, "uncertain", await this.lookup(order));
    }
  }

  /** Só a consulta resolve. Leitura que falha não é resposta: a ordem segue na fila até o prazo. */
  private async lookup(order: OpenOrder): Promise<Decision> {
    let lookup: BankingOperationLookup;
    try {
      lookup = await this.rail.bank.lookupOperation(order.idempotencyKey);
    } catch (error) {
      if (
        error instanceof PaglogAmbiguousOperationError ||
        error instanceof StarkAmbiguousOperationError
      ) {
        return review(
          "bank_lookup_ambiguous",
          "O extrato mostra mais de um lançamento para esta ordem. O dinheiro pode ter saído duas vezes.",
          "LOOKUP_AMBIGUOUS",
          order.providerPayoutId,
        );
      }
      return waitOrReview(order, Date.now(), "LOOKUP_UNAVAILABLE");
    }
    if (lookup.state === "FOUND") {
      // O diário acompanha o banco, mas não decide a ordem.
      await this.rail.journal.settle(order.idempotencyKey, lookup.movement).catch(() => undefined);
    }
    return decideLookup(
      order,
      lookup,
      this.scope.sourceWalletId,
      Date.now(),
      this.rail.movementKind,
    );
  }

  /** Devolve false para parar a conta: acabou o trabalho, ou algo saiu do esperado. */
  async payNext(): Promise<boolean> {
    const { data, error } = await this.service.rpc("eva_bank_payout_claim", {
      p_source_account_id: this.scope.sourceAccountId,
    });
    if (error) throw new Error("bank_payout_claim_unavailable");
    if (data === null || data === undefined) return false;

    const order: ClaimedOrder = {
      ...readOpenOrder(data),
      destinationWalletId: textAt(objectAt(data)?.destinationWalletId) ?? "",
    };
    this.receipt.claimed += 1;
    const { decision, keepGoing } = await this.send(order);
    return (await this.record(order, "processing", decision)) && keepGoing;
  }

  private async send(order: ClaimedOrder): Promise<{ decision: Decision; keepGoing: boolean }> {
    try {
      if (!this.rail.send) throw new BankingInvalidRequestError("Banco sem envio ligado.");
      const movement = await this.rail.send(this.scope, order);
      return { decision: decideMovement(movement), keepGoing: movement.status !== "REJECTED" };
    } catch (error) {
      if (
        error instanceof BankingInvalidRequestError ||
        error instanceof BankingCapabilityError ||
        error instanceof PaglogBlockedError ||
        error instanceof StarkBlockedError
      ) {
        return {
          keepGoing: true,
          decision: {
            status: "failed",
            providerStatus: "NOT_SENT",
            failureCode: "bank_request_invalid",
            failureReason: "A transferência foi recusada antes do envio. Nenhum dinheiro saiu.",
          },
        };
      }
      if (error instanceof BankingIdempotencyConflictError) {
        return {
          keepGoing: true,
          decision: review(
            "bank_idempotency_conflict",
            "A chave desta ordem já foi usada em outro pedido. Confira o extrato antes de decidir.",
            "IDEMPOTENCY_CONFLICT",
          ),
        };
      }
      // Pode ter sido antes ou depois do envio: não há como provar, então é incerteza.
      return {
        keepGoing: false,
        decision: { status: "uncertain", providerStatus: "SEND_INTERRUPTED" },
      };
    }
  }

  /** Falha aqui deixa a ordem como estava; a reconciliação a recolhe pelo banco. Nunca reenvia. */
  private async record(
    order: OpenOrder,
    expectedStatus: "processing" | "uncertain",
    decision: Decision,
  ): Promise<boolean> {
    const needsReview = decision.status === "review";
    const { data, error } = await this.service.rpc("eva_bank_payout_outcome", {
      p_payout_id: order.payoutId,
      p_expected_status: expectedStatus,
      p_status: needsReview ? "uncertain" : decision.status,
      p_provider_payout_id:
        "providerPayoutId" in decision ? (decision.providerPayoutId ?? null) : null,
      p_provider_status: decision.providerStatus,
      p_failure_code: "failureCode" in decision ? decision.failureCode : null,
      p_failure_reason: "failureReason" in decision ? decision.failureReason : null,
    });
    if (error || objectAt(data)?.recorded !== true) {
      this.receipt.recordErrors += 1;
      logFailure({
        fn: FUNCTION_NAME,
        event: "bank_payout_outcome_not_recorded",
        reason: error ? "bank_payout_outcome_unavailable" : "bank_payout_outcome_stale",
        message:
          "Não consegui gravar o resultado da ordem; a reconciliação vai resolvê-la pelo banco, sem reenviar.",
        context: { payout_id: order.payoutId, decided_status: decision.status },
      });
      return false;
    }
    if (needsReview) {
      this.receipt.needsReview += 1;
      logFailure({
        fn: FUNCTION_NAME,
        event: "bank_payout_review_required",
        reason: decision.failureCode,
        message: `Ordem travada à espera de pessoa: ${decision.failureReason}`,
        context: { payout_id: order.payoutId, empresa_id: this.scope.empresaId },
      });
    } else {
      this.receipt[decision.status] += 1;
    }
    return true;
  }
}

/** Rotina do banco, sem conta nem conexão: falha aqui é registrada e não para o pagamento. */
async function housekeeping(
  service: BankRpcClient,
  name: string,
  parameters: Record<string, unknown>,
  message: string,
): Promise<Record<string, unknown> | undefined> {
  const { data, error } = await service.rpc(name, parameters);
  const result = objectAt(data);
  if (error || !result) {
    logFailure({
      fn: FUNCTION_NAME,
      event: "bank_payout_housekeeping_failed",
      reason: `${name}_unavailable`,
      message,
      context: {},
    });
    return undefined;
  }
  return result;
}

const countAt = (value: unknown) => (typeof value === "number" ? value : 0);

async function runScopes(
  service: BankRpcClient,
  providerCode: string,
  rail: PayoutRail,
  receipt: BankPayoutWorkerReceipt,
  hasTime: () => boolean,
): Promise<void> {
  const { data, error } = await service.rpc("eva_bank_payout_scopes", {
    p_provider: providerCode,
  });
  if (error || !Array.isArray(data)) throw new Error("bank_payout_scopes_unavailable");

  const scopes = data.map(readScope);
  receipt.scopes += scopes.length;

  for (const scope of scopes) {
    if (!hasTime()) break;
    try {
      const run = new ScopeRun(service, scope, await rail.open(service, scope), receipt, hasTime);
      await run.reconcile();
      if (!run.canSend) {
        logFailure({
          fn: FUNCTION_NAME,
          event: "bank_payout_send_blocked",
          reason: "bank_payout_destination_unavailable",
          message:
            "Esta conta tem ordens, mas o banco dela ainda não tem como enviar; elas continuam aprovadas.",
          context: { provider: providerCode, empresa_id: scope.empresaId },
        });
        continue;
      }
      while (hasTime() && receipt.claimed < MAX_SENDS_PER_RUN && (await run.payNext()));
    } catch {
      receipt.scopeErrors += 1;
      logFailure({
        fn: FUNCTION_NAME,
        event: "bank_payout_scope_failed",
        reason: "bank_payout_scope_unavailable",
        message:
          "Não consegui processar as ordens desta empresa agora; as que não foram enviadas continuam aprovadas.",
        context: { empresa_id: scope.empresaId, environment: scope.environment },
      });
    }
  }
}

export async function runBankPayoutWorker(
  service: BankRpcClient,
  rails: Readonly<Record<string, PayoutRail>> = PAYOUT_RAILS,
): Promise<BankPayoutWorkerReceipt> {
  const receipt: BankPayoutWorkerReceipt = {
    scopes: 0,
    scopeErrors: 0,
    claimed: 0,
    paid: 0,
    failed: 0,
    uncertain: 0,
    needsReview: 0,
    recordErrors: 0,
    overdueMarked: 0,
    bridgeFailuresOpen: 0,
  };
  const bridge = await housekeeping(
    service,
    "eva_bank_bridge_retry",
    { p_limit: BRIDGE_RETRY_LIMIT },
    "Não consegui repetir as falhas da ponte da comissão; as comissões afetadas seguem sem pagar.",
  );
  receipt.bridgeFailuresOpen = countAt(bridge?.open);
  const startedAt = Date.now();
  const hasTime = () => Date.now() - startedAt < RUN_BUDGET_MS;
  try {
    for (const [providerCode, rail] of Object.entries(rails)) {
      await runScopes(service, providerCode, rail, receipt, hasTime);
    }
  } finally {
    const overdue = await housekeeping(
      service,
      "eva_bank_payout_expire_overdue",
      {},
      "Não consegui marcar as ordens vencidas; a tela da Diretoria marca de novo ao abrir.",
    );
    receipt.overdueMarked = countAt(overdue?.marked);
  }
  return receipt;
}
