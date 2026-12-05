// Edge pedidos-channels: motor de canais externos do MobiPedidos.
//
//   POST /tick              poll, processamento e saída. Só com x-channels-secret.
//   POST /webhook/{canal}   público; o adaptador valida a assinatura sobre o corpo cru.
//
// Regras do caminho: gravar antes do ack; deduplicar por conexão e id do evento; a loja
// vem sempre da conexão, nunca do corpo; nada disso toca o caminho crítico do checkout.
// Fica desligada até EVA_PEDIDOS_CHANNELS_ENABLED=true e channels_ingest_enabled.
import { type ChannelAdapter, ChannelError, type ChannelEvent } from "./ports.ts";
import { runReviews, type ReviewsDeps, type ReviewsReport } from "./reviews.ts";

export type RpcResult = { data: unknown; error: { message?: string; code?: string } | null };
export type RpcClient = {
  rpc: (fn: string, args: Record<string, unknown>) => PromiseLike<RpcResult>;
};

export type Connection = {
  connection_id: string;
  restaurant_id: string;
  channel_code: string;
  external_merchant_id: string;
  status: string;
};

type ClaimedEvent = {
  inbox_id: string;
  connection_id: string;
  channel_code: string;
  external_order_id: string | null;
  event_type: string;
  external_status: string | null;
  payload: { reason_code?: string };
};

type ClaimedCommand = {
  outbox_id: string;
  payload: {
    channel: string;
    connection_id: string;
    order_id?: string;
    external_order_id: string;
    command: "confirm" | "start_preparation" | "ready" | "dispatch" | "cancel";
    reason_code?: string;
  };
};

export type TickReport = {
  polled: number;
  duplicates: number;
  acked: number;
  unmapped: number;
  processed: number;
  retried: number;
  commandsSent: number;
  commandsFailed: number;
  reviews?: ReviewsReport;
};

export type ChannelDeps = {
  enabled: boolean;
  client: () => RpcClient | null;
  adapters: Map<string, ChannelAdapter>;
  cronSecret: string | undefined;
  /** Registra adaptadores configurados no banco (parceiros Open Delivery) antes de cada rodada. */
  refreshAdapters?: (client: RpcClient) => Promise<void>;
  /** Checagem barata do formato do webhook, antes de qualquer consulta ao banco. false = 401. */
  webhookPrecheck?: (channel: string, headers: Headers) => boolean;
  /** Avaliações dos canais. Opcional; as RPCs recusam enquanto a flag estiver desligada. */
  reviews?: ReviewsDeps;
  /** Recebe só códigos, nunca corpo de pedido. */
  log?: (event: Record<string, unknown>) => void;
};

const MAX_WEBHOOK_BYTES = 256 * 1024;

const STATUS_TARGET: Record<string, string> = {
  "order.confirmed": "confirmed",
  "order.preparing": "preparing",
  "order.ready": "ready",
  "order.dispatched": "out_for_delivery",
  "order.concluded": "completed",
  "order.cancelled": "cancelled",
  "order.cancellation_requested": "cancellation_requested",
  "order.cancellation_failed": "cancellation_failed",
};

async function call<T>(client: RpcClient, fn: string, args: Record<string, unknown>): Promise<T> {
  const { data, error } = await client.rpc(fn, args);
  if (error) throw new Error(error.message ?? "MP-CHANNEL-500-RPC");
  return data as T;
}

function errorCode(error: unknown): string {
  const message = error instanceof Error ? error.message : "";
  return /^MP-[A-Z]+-[0-9]{3}-[A-Z_]+$/.test(message) ? message : "MP-CHANNEL-500-UNEXPECTED";
}

function toInboxEvent(event: ChannelEvent): Record<string, unknown> {
  return {
    external_event_id: event.externalEventId,
    external_order_id: event.externalOrderId,
    event_type: event.type,
    external_status: event.externalStatus,
    occurred_at: event.occurredAt,
    payload: event.reasonCode ? { reason_code: event.reasonCode } : {},
  };
}

/** Grava os eventos e devolve os ids que podem receber ack. */
/** Sinal de saúde do canal para o alerta de canal caído. Melhor esforço: nunca derruba o tick. */
async function signal(
  client: RpcClient,
  connectionId: string,
  kind: "order" | "ok" | "polled" | "error",
  code?: string,
): Promise<void> {
  try {
    await client.rpc("mobipedidos_channel_record_signal", {
      p_connection_id: connectionId,
      p_kind: kind,
      p_error_code: code ?? null,
    });
  } catch (_error) {
    // sem sinal não há alerta, mas o pedido segue
  }
}

async function persistEvents(
  client: RpcClient,
  connections: Map<string, Connection>,
  events: ChannelEvent[],
  report: TickReport,
): Promise<string[]> {
  const persisted: string[] = [];
  for (const event of events) {
    const connection = connections.get(event.externalMerchantId);
    if (!connection) {
      report.unmapped += 1;
      continue;
    }
    const result = await call<{ duplicate: boolean }>(client, "mobipedidos_channel_receive_event", {
      p_connection_id: connection.connection_id,
      p_event: toInboxEvent(event),
    });
    if (result.duplicate) report.duplicates += 1;
    persisted.push(event.externalEventId);
  }
  return persisted;
}

async function handleEvent(
  client: RpcClient,
  adapter: ChannelAdapter,
  event: ClaimedEvent,
  merchantId?: string,
): Promise<void> {
  if (!event.external_order_id) throw new ChannelError("MP-CHANNEL-400-EVENT", false);

  if (event.event_type === "order.placed") {
    const order = await adapter.fetchOrder(event.external_order_id, { merchantId });
    await call(client, "mobipedidos_channel_ingest_order", {
      p_connection_id: event.connection_id,
      p_order: order,
    });
    const reasons = await adapter.listCancellationReasons(event.external_order_id);
    await call(client, "mobipedidos_channel_set_reasons", {
      p_connection_id: event.connection_id,
      p_external_order_id: event.external_order_id,
      p_reasons: reasons,
    });
    return;
  }

  await call(client, "mobipedidos_channel_apply_status", {
    p_connection_id: event.connection_id,
    p_external_order_id: event.external_order_id,
    p_target: STATUS_TARGET[event.event_type],
    p_external_status: event.external_status,
    p_reason_code: event.payload?.reason_code ?? null,
    p_request_id: event.inbox_id,
  });
}

async function drainInbox(deps: ChannelDeps, client: RpcClient, report: TickReport): Promise<void> {
  const events = await call<ClaimedEvent[]>(client, "mobipedidos_channel_claim_events", {
    p_limit: 50,
    p_lease_seconds: 60,
  });
  const merchants = new Map<string, string>();
  for (const event of events) {
    const adapter = deps.adapters.get(event.channel_code);
    try {
      if (!adapter) throw new ChannelError("MP-CHANNEL-503-ADAPTER", true);
      if (!merchants.has(event.connection_id)) {
        const list = await call<Connection[]>(client, "mobipedidos_channel_list_connections", {
          p_channel_code: event.channel_code,
        });
        for (const c of list) merchants.set(c.connection_id, c.external_merchant_id);
      }
      await handleEvent(client, adapter, event, merchants.get(event.connection_id));
      await call(client, "mobipedidos_channel_finish_event", {
        p_inbox_id: event.inbox_id,
        p_outcome: "processed",
      });
      report.processed += 1;
      await signal(
        client,
        event.connection_id,
        event.event_type === "order.placed" ? "order" : "ok",
      );
    } catch (error) {
      report.retried += 1;
      await signal(client, event.connection_id, "error", errorCode(error));
      await call(client, "mobipedidos_channel_finish_event", {
        p_inbox_id: event.inbox_id,
        p_outcome: "retry",
        p_error: errorCode(error),
      });
    }
  }
}

async function drainOutbox(
  deps: ChannelDeps,
  client: RpcClient,
  report: TickReport,
): Promise<void> {
  const commands = await call<ClaimedCommand[]>(client, "mobipedidos_channel_claim_outbox", {
    p_limit: 50,
    p_lease_seconds: 60,
  });
  const merchants = new Map<string, string>();
  for (const { outbox_id, payload } of commands) {
    const adapter = deps.adapters.get(payload.channel);
    try {
      if (!adapter) throw new ChannelError("MP-CHANNEL-503-ADAPTER", true);
      if (!merchants.has(payload.connection_id)) {
        const list = await call<Connection[]>(client, "mobipedidos_channel_list_connections", {
          p_channel_code: payload.channel,
        });
        for (const c of list) merchants.set(c.connection_id, c.external_merchant_id);
      }
      await adapter.sendCommand({
        merchantId: merchants.get(payload.connection_id),
        orderId: payload.order_id,
        command: payload.command,
        externalOrderId: payload.external_order_id,
        reasonCode: payload.reason_code,
      });
      await call(client, "mobipedidos_channel_finish_outbox", {
        p_outbox_id: outbox_id,
        p_ok: true,
      });
      report.commandsSent += 1;
    } catch (error) {
      report.commandsFailed += 1;
      await signal(client, payload.connection_id, "error", errorCode(error));
      await call(client, "mobipedidos_channel_finish_outbox", {
        p_outbox_id: outbox_id,
        p_ok: false,
        p_retryable: error instanceof ChannelError ? error.retryable : true,
        p_error: errorCode(error),
      });
    }
  }
}

/** Uma rodada completa. Falha de um canal não impede os demais. */
export async function runTick(deps: ChannelDeps, client: RpcClient): Promise<TickReport> {
  const report: TickReport = {
    polled: 0,
    duplicates: 0,
    acked: 0,
    unmapped: 0,
    processed: 0,
    retried: 0,
    commandsSent: 0,
    commandsFailed: 0,
  };

  try {
    for (const adapter of deps.adapters.values()) {
      const list = await call<Connection[]>(client, "mobipedidos_channel_list_connections", {
        p_channel_code: adapter.channelCode,
      });
      if (list.length === 0) continue;
      const connections = new Map(list.map((c) => [c.external_merchant_id, c]));
      try {
        const events = await adapter.pollEvents([...connections.keys()]);
        report.polled += events.length;
        const persisted = await persistEvents(client, connections, events, report);
        if (persisted.length > 0) {
          await adapter.ackEvents(persisted);
          report.acked += persisted.length;
        }
        for (const connection of list) {
          await signal(client, connection.connection_id, "polled");
          await call(client, "mobipedidos_channel_record_store_state", {
            p_connection_id: connection.connection_id,
            p_state: await adapter.fetchStoreState(connection.external_merchant_id),
            p_polled: true,
          });
        }
      } catch (error) {
        for (const connection of list) {
          await signal(client, connection.connection_id, "error", errorCode(error));
        }
        deps.log?.({
          event: "channel_poll_failed",
          channel: adapter.channelCode,
          code: errorCode(error),
        });
      }
    }

    await drainInbox(deps, client, report);
    await drainOutbox(deps, client, report);
  } finally {
    // Com a flag desligada a fila lança erro: o telefone vencido sai do mesmo jeito.
    await call(client, "mobipedidos_channel_purge_contacts", {}).catch((error) => {
      deps.log?.({ event: "channel_purge_failed", code: errorCode(error) });
    });
    if (deps.reviews && deps.reviews.adapters.size > 0) {
      report.reviews = await runReviews(deps.reviews, client);
    }
  }
  return report;
}

function json(status: number, body: Record<string, unknown>): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { "content-type": "application/json" },
  });
}

function sameSecret(a: string, b: string): boolean {
  const left = new TextEncoder().encode(a);
  const right = new TextEncoder().encode(b);
  if (left.length !== right.length) return false;
  let diff = 0;
  for (let i = 0; i < left.length; i += 1) diff |= left[i] ^ right[i];
  return diff === 0;
}

async function handleWebhook(
  deps: ChannelDeps,
  client: RpcClient,
  channel: string,
  request: Request,
): Promise<Response> {
  const adapter = deps.adapters.get(channel);
  if (!adapter) return json(404, { code: "MP-CHANNEL-404-ADAPTER" });

  const raw = await request.text();
  if (new TextEncoder().encode(raw).length > MAX_WEBHOOK_BYTES) {
    return json(413, { code: "MP-CHANNEL-413-BODY" });
  }
  const events = await adapter.parseWebhook(raw, request.headers);
  if (events === null) return json(401, { code: "MP-CHANNEL-401-SIGNATURE" });

  const list = await call<Connection[]>(client, "mobipedidos_channel_list_connections", {
    p_channel_code: channel,
  });
  const connections = new Map(list.map((c) => [c.external_merchant_id, c]));
  const report = { unmapped: 0, duplicates: 0 } as TickReport;
  await persistEvents(client, connections, events, report);
  return json(200, { ok: true });
}

export function createChannelsHandler(deps: ChannelDeps): (request: Request) => Promise<Response> {
  return async (request) => {
    if (!deps.enabled) return json(503, { code: "MP-CHANNEL-503-DISABLED" });
    if (request.method !== "POST") return json(405, { code: "MP-CHANNEL-405-METHOD" });

    const client = deps.client();
    if (!client) return json(503, { code: "MP-CHANNEL-503-CONFIG" });

    const path = new URL(request.url).pathname;
    try {
      if (path.endsWith("/tick")) {
        const secret = request.headers.get("x-channels-secret") ?? "";
        if (!deps.cronSecret || !sameSecret(secret, deps.cronSecret)) {
          return json(401, { code: "MP-CHANNEL-401-SECRET" });
        }
        await deps.refreshAdapters?.(client);
        return json(200, { ok: true, report: await runTick(deps, client) });
      }
      const webhook = path.match(/\/webhook\/([a-z0-9]{2,20})$/);
      if (webhook) {
        if (deps.webhookPrecheck && !deps.webhookPrecheck(webhook[1], request.headers)) {
          return json(401, { code: "MP-CHANNEL-401-SIGNATURE" });
        }
        await deps.refreshAdapters?.(client);
        return await handleWebhook(deps, client, webhook[1], request);
      }
      return json(404, { code: "MP-CHANNEL-404-ROUTE" });
    } catch (error) {
      const code = errorCode(error);
      deps.log?.({ event: "channels_failed", code });
      return json(code === "MP-CHANNEL-503-DISABLED" ? 503 : 500, { code });
    }
  };
}
