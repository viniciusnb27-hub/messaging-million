export type EventInboxWorkerService = {
  rpc(
    name: string,
    parameters: Record<string, unknown>,
  ): PromiseLike<{ data: unknown; error: unknown }>;
};

export type EventInboxWorkerFlags = {
  /** Caixa de eventos de produto (MobiPedidos, LSX). */
  productEvents: boolean;
  /** Devolve à fila Asaas atual o pagamento HELD cuja correlação já existe. */
  asaasRequeueCorrelated: boolean;
  /** Baixa recebíveis das contas Asaas de cliente (Luto, Celomar). */
  customerAccounts: boolean;
};

export type EventInboxWorkerReceipt = {
  rounds: number;
  claimed: number;
  processed: number;
  waiting: number;
  ignored: number;
  dead: number;
  asaasRequeued: number;
  customerAccounts: number;
  externalEffects: false;
};

const BATCH_LIMIT = 100;
const MAX_ROUNDS = 20;

/** Cada flag só vale com o texto exato "true"; ausente ou outro valor = desligado. */
export function eventInboxWorkerFlags(
  env: Record<string, string | undefined>,
): EventInboxWorkerFlags {
  return {
    productEvents: env.EVA_EVENT_INBOX_PRODUCT_EVENTS_ENABLED === "true",
    asaasRequeueCorrelated: env.EVA_EVENT_INBOX_ASAAS_REQUEUE_ENABLED === "true",
    customerAccounts: env.EVA_EVENT_INBOX_CUSTOMER_ACCOUNTS_ENABLED === "true",
  };
}

function count(value: unknown): number {
  if (typeof value !== "number" || !Number.isSafeInteger(value) || value < 0) {
    throw new Error("event_inbox_worker_unavailable");
  }
  return value;
}

async function call(
  service: EventInboxWorkerService,
  name: string,
  parameters: Record<string, unknown>,
): Promise<Record<string, unknown>> {
  const { data, error } = await service.rpc(name, parameters);
  if (error || !data || typeof data !== "object" || Array.isArray(data)) {
    throw new Error("event_inbox_worker_unavailable");
  }
  const receipt = data as Record<string, unknown>;
  if (receipt.externalEffects !== false) throw new Error("event_inbox_worker_unavailable");
  return receipt;
}

/**
 * Esvazia a caixa em rodadas de até 100 eventos, até a fila acabar, o limite de
 * rodadas ou o tempo da rodada. Não fala com provedor: só RPCs de banco.
 */
export async function runEventInboxWorker(
  service: EventInboxWorkerService,
  flags: EventInboxWorkerFlags,
  options: { budgetMs?: number; now?: () => number } = {},
): Promise<EventInboxWorkerReceipt> {
  const now = options.now ?? Date.now;
  const deadline = now() + (options.budgetMs ?? 40_000);
  const receipt: EventInboxWorkerReceipt = {
    rounds: 0,
    claimed: 0,
    processed: 0,
    waiting: 0,
    ignored: 0,
    dead: 0,
    asaasRequeued: 0,
    customerAccounts: 0,
    externalEffects: false,
  };

  if (flags.asaasRequeueCorrelated) {
    const requeue = await call(service, "eva_finance_asaas_inbox_requeue_correlated", {
      p_limit: BATCH_LIMIT,
    });
    receipt.asaasRequeued = count(requeue.requeued);
  }

  if (flags.productEvents) {
    while (receipt.rounds < MAX_ROUNDS && now() < deadline) {
      const round = await call(service, "eva_event_inbox_process", {
        p_source: null,
        p_limit: BATCH_LIMIT,
      });
      receipt.rounds += 1;
      const claimed = count(round.claimed);
      receipt.claimed += claimed;
      receipt.processed += count(round.processed);
      receipt.waiting += count(round.waiting);
      receipt.ignored += count(round.ignored);
      receipt.dead += count(round.dead);
      if (claimed < BATCH_LIMIT) break;
    }
  }

  if (flags.customerAccounts) {
    const accounts = await call(service, "eva_billing_customer_accounts_inbox_process", {
      p_limit: BATCH_LIMIT,
    });
    if (!Array.isArray(accounts.accounts)) throw new Error("event_inbox_worker_unavailable");
    receipt.customerAccounts = accounts.accounts.length;
  }

  return receipt;
}
