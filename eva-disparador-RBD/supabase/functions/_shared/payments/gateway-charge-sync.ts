import { failureLogger, failureReason } from "../failure-log.ts";
import {
  GATEWAY_CONNECTIONS,
  type GatewayConnections,
  type GatewayConnectionService,
  openPaglogProvider,
  openStarkProvider,
} from "./gateway-connections.ts";
import {
  createGatewayEventStore,
  type GatewayEventAdapter,
  type GatewayEventReceipt,
  processGatewayEvents,
} from "./gateway-event-processor.ts";
import type { BillingEnvironment } from "./gateway-routing.ts";
import { PAGLOG_PROVIDER_KEY, paglogEventAdapter } from "./paglog-webhook.ts";
import type { ChargeStatus, PaymentProvider } from "./payment-provider.ts";
import { STARK_PROVIDER_KEY, starkEventAdapter } from "./stark-webhook.ts";

// Sincronização de cobranças para provedor sem webhook documentado.
//
// O banco entrega um lote limitado de cobranças abertas, já com as travas conferidas (provedor
// ligado e flags da empresa). Para cada uma: lê o status no provedor e, se mudou, entrega um evento
// canônico na caixa de eventos; a mesma cobrança e o mesmo status nunca geram dois eventos. Em
// seguida o processador genérico roda a caixa, e é ele quem dá a baixa, uma vez só.
//
// Só leitura no provedor. Falha de leitura adia aquela cobrança e não para o lote. Status fora do
// documentado nunca é presumido: a cobrança segue aberta e, depois de várias falhas, vira alerta.

const fail = failureLogger("gateway-charge-sync");

const DEFAULT_BATCH = 25;

export type ChargeSyncItem = {
  chargeId: string;
  empresaId: string;
  environment: BillingEnvironment;
  billingAccountId: string;
  accountRef: string;
  externalChargeId: string;
};

export type ChargeSyncCanonicalEvent = {
  eventId: string;
  eventType: string;
  occurredAt: string;
  externalChargeId: string;
  amountCents: string;
};

export type ChargeSyncDelivery = "DELIVERED" | "DUPLICATE" | "REVIEW";

export type ChargeSyncStore = {
  due(providerKey: string, limit: number): Promise<ChargeSyncItem[]>;
  deliver(chargeId: string, event: ChargeSyncCanonicalEvent): Promise<ChargeSyncDelivery>;
  note(chargeId: string, outcome: "PENDING" | "FAILED", reason: string | null): Promise<void>;
};

export type ChargeSyncReceipt = {
  claimed: number;
  pending: number;
  delivered: number;
  duplicates: number;
  review: number;
  failed: number;
  externalEffects: false;
};

type ChargeReader = Pick<PaymentProvider, "getCharge">;

const EVENT_BY_STATUS: Partial<Readonly<Record<ChargeStatus, string>>> = {
  PAID: "PAYMENT_CONFIRMED",
  SETTLED: "PAYMENT_SETTLED",
  CANCELLED: "CHARGE_CANCELLED",
  EXPIRED: "CHARGE_EXPIRED",
};

export async function syncGatewayCharges(input: {
  providerKey: string;
  store: ChargeSyncStore;
  openReader(item: ChargeSyncItem): Promise<ChargeReader | null>;
  now?: () => Date;
  limit?: number;
}): Promise<ChargeSyncReceipt> {
  const items = await input.store.due(input.providerKey, input.limit ?? DEFAULT_BATCH);
  const now = input.now ?? (() => new Date());
  const readers = new Map<string, Promise<ChargeReader | null>>();
  const receipt: ChargeSyncReceipt = {
    claimed: items.length,
    pending: 0,
    delivered: 0,
    duplicates: 0,
    review: 0,
    failed: 0,
    externalEffects: false,
  };

  for (const item of items) {
    try {
      let reader = readers.get(item.billingAccountId);
      if (!reader) {
        reader = input.openReader(item);
        readers.set(item.billingAccountId, reader);
      }
      const connected = await reader;
      if (!connected) {
        receipt.failed += 1;
        await input.store.note(item.chargeId, "FAILED", "connection_unavailable");
        continue;
      }
      const charge = await connected.getCharge(item.externalChargeId).catch(() => null);
      if (!charge) {
        receipt.failed += 1;
        await input.store.note(item.chargeId, "FAILED", "charge_read_failed");
        continue;
      }
      if (charge.status === "PENDING") {
        receipt.pending += 1;
        await input.store.note(item.chargeId, "PENDING", null);
        continue;
      }
      const eventType = EVENT_BY_STATUS[charge.status];
      if (!eventType) {
        receipt.failed += 1;
        await input.store.note(item.chargeId, "FAILED", "charge_status_unhandled");
        continue;
      }
      const delivery = await input.store.deliver(item.chargeId, {
        // Id estável por cobrança e status: uma releitura nunca vira outro evento.
        eventId: `sync:${item.chargeId}:${eventType}`,
        eventType,
        // A API não informa a hora do pagamento: vale a primeira leitura que o viu.
        occurredAt: now().toISOString(),
        externalChargeId: item.externalChargeId,
        amountCents: charge.amountCents.toString(),
      });
      if (delivery === "DELIVERED") receipt.delivered += 1;
      else if (delivery === "DUPLICATE") receipt.duplicates += 1;
      else receipt.review += 1;
    } catch (error) {
      // A reserva da cobrança expira sozinha e a próxima rodada tenta de novo.
      receipt.failed += 1;
      fail("gateway_charge_sync_item_failed", failureReason(error, "sync_failed"), {
        message:
          "Não consegui sincronizar uma cobrança nesta rodada; ela segue aberta e a próxima rodada tenta de novo.",
        context: { providerKey: input.providerKey, chargeId: item.chargeId },
      });
    }
  }
  return receipt;
}

const isRecord = (value: unknown): value is Record<string, unknown> =>
  typeof value === "object" && value !== null && !Array.isArray(value);

function dueItem(value: unknown): ChargeSyncItem {
  if (
    !isRecord(value) ||
    typeof value.chargeId !== "string" ||
    typeof value.empresaId !== "string" ||
    (value.environment !== "sandbox" && value.environment !== "production") ||
    typeof value.billingAccountId !== "string" ||
    typeof value.accountRef !== "string" ||
    typeof value.externalChargeId !== "string"
  ) {
    throw new Error("gateway_charge_sync_due_invalid");
  }
  return {
    chargeId: value.chargeId,
    empresaId: value.empresaId,
    environment: value.environment,
    billingAccountId: value.billingAccountId,
    accountRef: value.accountRef,
    externalChargeId: value.externalChargeId,
  };
}

type SyncService = {
  rpc(name: string, args?: Record<string, unknown>): PromiseLike<{ data: unknown; error: unknown }>;
};

/** Adaptador de dados: só aqui a sincronização fala com o banco. */
export function createChargeSyncStore(service: SyncService): ChargeSyncStore {
  return {
    async due(providerKey, limit) {
      const { data, error } = await service.rpc("eva_gateway_charge_sync_due", {
        p_provider_key: providerKey,
        p_limit: limit,
      });
      if (error || !isRecord(data) || !Array.isArray(data.items)) {
        throw new Error("gateway_charge_sync_due_unavailable");
      }
      return data.items.map(dueItem);
    },
    async deliver(chargeId, event) {
      const { data, error } = await service.rpc("eva_gateway_charge_sync_deliver", {
        p_charge_id: chargeId,
        p_canonical: event,
      });
      if (error || !isRecord(data)) throw new Error("gateway_charge_sync_deliver_unavailable");
      if (data.delivered === true) return "DELIVERED";
      return data.status === "REVIEW" ? "REVIEW" : "DUPLICATE";
    },
    async note(chargeId, outcome, reason) {
      const { error } = await service.rpc("eva_gateway_charge_sync_note", {
        p_charge_id: chargeId,
        p_outcome: outcome,
        p_reason: reason,
      });
      if (error) throw new Error("gateway_charge_sync_note_unavailable");
    },
  };
}

export type ChargeSyncProvider = {
  providerKey: string;
  adapter: GatewayEventAdapter;
  openReader(item: ChargeSyncItem): Promise<ChargeReader | null>;
};

/**
 * Só provedor com conexão ligada entra na rodada. Provedor novo sem webhook entra aqui. O C6 fica de
 * fora: sem cobrança emitida, não há o que ler.
 */
export function chargeSyncProviders(
  service: GatewayConnectionService,
  connections: GatewayConnections = GATEWAY_CONNECTIONS,
): ChargeSyncProvider[] {
  const providers: ChargeSyncProvider[] = [];
  const { paglog, stark } = connections;
  if (paglog) {
    providers.push({
      providerKey: PAGLOG_PROVIDER_KEY,
      adapter: paglogEventAdapter,
      openReader: (item) => openPaglogProvider(paglog, service, { ...item, allowSuspended: true }),
    });
  }
  if (stark) {
    providers.push({
      providerKey: STARK_PROVIDER_KEY,
      adapter: starkEventAdapter,
      openReader: (item) => openStarkProvider(stark, service, { ...item, allowSuspended: true }),
    });
  }
  return providers;
}

export type ChargeSyncRun = {
  providers: { providerKey: string; charges: ChargeSyncReceipt; events: GatewayEventReceipt }[];
  externalEffects: false;
};

export async function runGatewayChargeSync(
  service: SyncService,
  providers: readonly ChargeSyncProvider[] = chargeSyncProviders(service),
): Promise<ChargeSyncRun> {
  const store = createChargeSyncStore(service);
  const run: ChargeSyncRun = { providers: [], externalEffects: false };
  for (const provider of providers) {
    const charges = await syncGatewayCharges({
      providerKey: provider.providerKey,
      store,
      openReader: provider.openReader,
    });
    const events = await processGatewayEvents({
      providerKey: provider.providerKey,
      adapter: provider.adapter,
      store: createGatewayEventStore(service),
    });
    run.providers.push({ providerKey: provider.providerKey, charges, events });
  }
  return run;
}
