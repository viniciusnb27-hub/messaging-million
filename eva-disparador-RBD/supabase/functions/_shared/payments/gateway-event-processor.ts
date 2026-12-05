import { failureLogger, failureReason } from "../failure-log.ts";
import type { PaymentProvider, VerifiedPaymentEvent, WebhookAccount } from "./payment-provider.ts";

// Processador da caixa de eventos de gateway, genérico por provider_key.
//
// Lê o corpo guardado, confere com verifyWebhook do adapter e decide pelo evento canônico:
// - evento da sincronização de cobranças (origin "sync"): quem o escreveu foi o próprio worker, por
//   RPC só de serviço, a partir de uma leitura autenticada no provedor. Não há assinatura a conferir;
// - adapter bloqueado: fica pendente, sem limite de tempo, e nunca dá baixa;
// - verificação recusada: DEAD, visível, sem efeito;
// - tipo sem tratamento: fica pendente com o evento canônico gravado, para o tratamento futuro;
// - baixa de cobrança: o banco aplica uma vez só (eva_gateway_event_finish).
//
// Tipo de evento novo (conta, transferência, pagamento de saída) entra em EFFECT_BY_EVENT_TYPE.

const fail = failureLogger("gateway-event-processor");

type RpcResult = { data: unknown; error: unknown };

export type GatewayEventService = {
  rpc(name: string, args: Record<string, unknown>): PromiseLike<RpcResult>;
};

export type GatewayEventEffect = "charge_settlement";
export type GatewayEventStatus = "PROCESSED" | "WAITING" | "IGNORED" | "DEAD";

export type GatewayEventAdapter = {
  provider: Pick<PaymentProvider, "verifyWebhook">;
  /** Adapter sem API real: o evento espera, porque a recusa não diz nada sobre a assinatura. */
  isBlocked(error: unknown): boolean;
};

export type ClaimedGatewayEvent = {
  id: string;
  rawBody: Uint8Array;
  headers: Record<string, string>;
  /** Só o banco diz a origem: a entrada de webhook nunca grava um evento de sincronização. */
  origin?: "sync";
  /** Conta que recebeu o evento: o provedor confere contra ela. */
  account?: WebhookAccount;
};

export type CanonicalGatewayEvent = {
  eventId: string;
  eventType: string;
  occurredAt: string;
  externalChargeId: string;
  amountCents?: string;
};

export type GatewayEventFinish = {
  id: string;
  status: "PROCESSED" | "WAITING" | "DEAD";
  reason: string | null;
  canonical: CanonicalGatewayEvent | null;
  effect: GatewayEventEffect | null;
};

export type GatewayEventStore = {
  claim(providerKey: string, limit: number): Promise<ClaimedGatewayEvent[]>;
  finish(input: GatewayEventFinish): Promise<{ status: GatewayEventStatus; settled: boolean }>;
};

export type GatewayEventReceipt = {
  claimed: number;
  processed: number;
  waiting: number;
  ignored: number;
  dead: number;
  failed: number;
  settled: number;
  externalEffects: false;
};

const EFFECT_BY_EVENT_TYPE: ReadonlyMap<string, GatewayEventEffect> = new Map([
  ["PAYMENT_CONFIRMED", "charge_settlement"],
  ["PAYMENT_SETTLED", "charge_settlement"],
]);

const EVENT_ID = /^[A-Za-z0-9._:-]{1,255}$/;
const EVENT_TYPE = /^[A-Za-z0-9._:-]{1,120}$/;
const CHARGE_ID = /^[^\s\p{Cc}]{1,255}$/u;

function canonicalEvent(event: VerifiedPaymentEvent): CanonicalGatewayEvent | null {
  if (
    !EVENT_ID.test(event.eventId) ||
    !EVENT_TYPE.test(event.eventType) ||
    !CHARGE_ID.test(event.externalChargeId) ||
    Number.isNaN(Date.parse(event.occurredAt)) ||
    (event.amountCents !== undefined && event.amountCents <= 0n)
  ) {
    return null;
  }
  // event.payload fica de fora de propósito: o corpo já está guardado e não circula.
  return {
    eventId: event.eventId,
    eventType: event.eventType,
    occurredAt: event.occurredAt,
    externalChargeId: event.externalChargeId,
    ...(event.amountCents === undefined ? {} : { amountCents: event.amountCents.toString() }),
  };
}

/** O corpo de um evento de sincronização já é o evento canônico; formato estranho é DEAD. */
function syncedEvent(rawBody: Uint8Array): VerifiedPaymentEvent | null {
  try {
    const body: unknown = JSON.parse(new TextDecoder().decode(rawBody));
    if (
      !isRecord(body) ||
      typeof body.eventId !== "string" ||
      typeof body.eventType !== "string" ||
      typeof body.occurredAt !== "string" ||
      typeof body.externalChargeId !== "string" ||
      typeof body.amountCents !== "string"
    )
      return null;
    return {
      eventId: body.eventId,
      eventType: body.eventType as VerifiedPaymentEvent["eventType"],
      occurredAt: body.occurredAt,
      externalChargeId: body.externalChargeId,
      amountCents: BigInt(body.amountCents),
      payload: {},
    };
  } catch {
    return null;
  }
}

async function decide(
  adapter: GatewayEventAdapter,
  event: ClaimedGatewayEvent,
): Promise<GatewayEventFinish> {
  const base = { id: event.id, canonical: null, effect: null };
  let verified: VerifiedPaymentEvent | null;
  if (event.origin === "sync") {
    verified = syncedEvent(event.rawBody);
  } else {
    try {
      verified = await adapter.provider.verifyWebhook({
        headers: event.headers,
        rawBody: event.rawBody,
        ...(event.account ? { account: event.account } : {}),
      });
    } catch (error) {
      if (adapter.isBlocked(error)) {
        return { ...base, status: "WAITING", reason: "provider_adapter_blocked" };
      }
      return { ...base, status: "DEAD", reason: "verification_failed" };
    }
  }

  const canonical = verified && canonicalEvent(verified);
  if (!canonical) return { ...base, status: "DEAD", reason: "canonical_event_invalid" };
  const effect = EFFECT_BY_EVENT_TYPE.get(canonical.eventType) ?? null;
  if (!effect) return { ...base, canonical, status: "WAITING", reason: "event_handler_missing" };
  return { id: event.id, canonical, effect, status: "PROCESSED", reason: null };
}

export async function processGatewayEvents(input: {
  providerKey: string;
  adapter: GatewayEventAdapter;
  store: GatewayEventStore;
  limit?: number;
}): Promise<GatewayEventReceipt> {
  const events = await input.store.claim(input.providerKey, input.limit ?? 25);
  const receipt: GatewayEventReceipt = {
    claimed: events.length,
    processed: 0,
    waiting: 0,
    ignored: 0,
    dead: 0,
    failed: 0,
    settled: 0,
    externalEffects: false,
  };

  for (const event of events) {
    try {
      const result = await input.store.finish(await decide(input.adapter, event));
      if (result.status === "PROCESSED") receipt.processed += 1;
      else if (result.status === "WAITING") receipt.waiting += 1;
      else if (result.status === "IGNORED") receipt.ignored += 1;
      else receipt.dead += 1;
      if (result.settled) receipt.settled += 1;
    } catch (error) {
      // A reserva do evento expira e a próxima rodada tenta de novo.
      receipt.failed += 1;
      fail("gateway_event_finish_failed", failureReason(error, "finish_failed"), {
        message:
          "Não consegui fechar um evento de gateway nesta rodada; ele continua na caixa e a próxima rodada tenta de novo.",
        context: { providerKey: input.providerKey, eventId: event.id },
      });
    }
  }
  return receipt;
}

const isRecord = (value: unknown): value is Record<string, unknown> =>
  typeof value === "object" && value !== null && !Array.isArray(value);

function fromBase64(value: string): Uint8Array {
  return Uint8Array.from(atob(value), (character) => character.charCodeAt(0));
}

function claimedEvent(value: unknown): ClaimedGatewayEvent {
  if (
    !isRecord(value) ||
    typeof value.id !== "string" ||
    typeof value.rawBodyBase64 !== "string" ||
    !isRecord(value.headers)
  ) {
    throw new Error("gateway_event_claim_invalid");
  }
  const headers: Record<string, string> = {};
  for (const [name, header] of Object.entries(value.headers)) {
    if (typeof header === "string") headers[name] = header;
  }
  const { accountRef, environment } = value;
  return {
    id: value.id,
    rawBody: fromBase64(value.rawBodyBase64),
    headers,
    ...(value.origin === "sync" ? { origin: "sync" as const } : {}),
    ...(typeof accountRef === "string" &&
    accountRef &&
    (environment === "sandbox" || environment === "production")
      ? { account: { accountRef, environment } }
      : {}),
  };
}

const finishedStatuses = new Set<unknown>(["PROCESSED", "WAITING", "IGNORED", "DEAD"]);

/** Adaptador de dados: só aqui o processador fala com o banco. */
export function createGatewayEventStore(service: GatewayEventService): GatewayEventStore {
  return {
    async claim(providerKey, limit) {
      const { data, error } = await service.rpc("eva_gateway_event_claim", {
        p_provider_key: providerKey,
        p_limit: limit,
      });
      if (error || !isRecord(data) || !Array.isArray(data.events)) {
        throw new Error("gateway_event_claim_unavailable");
      }
      return data.events.map(claimedEvent);
    },
    async finish(input) {
      const { data, error } = await service.rpc("eva_gateway_event_finish", {
        p_event_id: input.id,
        p_status: input.status,
        p_reason: input.reason,
        p_canonical: input.canonical,
        p_effect: input.effect,
      });
      if (error || !isRecord(data) || !finishedStatuses.has(data.status)) {
        throw new Error("gateway_event_finish_unavailable");
      }
      return { status: data.status as GatewayEventStatus, settled: data.settled === true };
    },
  };
}
