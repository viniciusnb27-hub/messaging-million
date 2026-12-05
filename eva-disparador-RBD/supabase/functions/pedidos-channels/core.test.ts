import {
  type ChannelDeps,
  createChannelsHandler,
  type RpcClient,
  type RpcResult,
  runTick,
} from "./core.ts";
import { FakeChannel } from "./fake.ts";
import { type CanonicalOrder, ChannelError } from "./ports.ts";

function assertEquals<T>(actual: T, expected: T): void {
  if (JSON.stringify(actual) !== JSON.stringify(expected)) {
    throw new Error(`expected ${JSON.stringify(expected)}, received ${JSON.stringify(actual)}`);
  }
}

const ORDER: CanonicalOrder = {
  external_order_id: "ext-1",
  order_type: "pickup",
  customer: { name: "Cliente" },
  items: [{ name: "Pizza", quantity: 1, unit_price_cents: 1000 }],
  subtotal_cents: 1000,
  total_cents: 1000,
  payment: { method: "online", prepaid_cents: 1000, pending_cents: 0 },
};

// Banco de mentira com a mesma semântica de deduplicação e claim das RPCs.
class FakeDb implements RpcClient {
  inbox = new Map<string, { id: string; status: string; event: Record<string, unknown> }>();
  ingested: unknown[] = [];
  statuses: unknown[] = [];
  outbox: { outbox_id: string; payload: unknown; done?: string }[] = [];
  failReceive = false;
  calls: string[] = [];

  rpc(fn: string, args: Record<string, unknown>): Promise<RpcResult> {
    this.calls.push(fn);
    return Promise.resolve(this.handle(fn, args));
  }

  private handle(fn: string, args: Record<string, unknown>): RpcResult {
    switch (fn) {
      case "mobipedidos_channel_list_connections":
        return {
          data: [
            {
              connection_id: "conn-a",
              restaurant_id: "rest-a",
              channel_code: "ifood",
              external_merchant_id: "merchant-a",
              status: "active",
            },
          ],
          error: null,
        };
      case "mobipedidos_channel_receive_event": {
        if (this.failReceive) return { data: null, error: { message: "MP-CHANNEL-500-RPC" } };
        const event = args.p_event as { external_event_id: string };
        const duplicate = this.inbox.has(event.external_event_id);
        if (!duplicate) {
          this.inbox.set(event.external_event_id, {
            id: event.external_event_id,
            status: "received",
            event: args.p_event as Record<string, unknown>,
          });
        }
        return { data: { duplicate }, error: null };
      }
      case "mobipedidos_channel_claim_events": {
        const claimed = [...this.inbox.values()].filter((r) => r.status === "received");
        claimed.forEach((r) => (r.status = "processing"));
        return {
          data: claimed.map((r) => ({
            inbox_id: r.id,
            connection_id: "conn-a",
            channel_code: "ifood",
            ...r.event,
          })),
          error: null,
        };
      }
      case "mobipedidos_channel_finish_event": {
        const row = this.inbox.get(args.p_inbox_id as string)!;
        row.status = args.p_outcome === "retry" ? "received" : "processed";
        return { data: { status: row.status }, error: null };
      }
      case "mobipedidos_channel_ingest_order":
        this.ingested.push(args.p_order);
        return { data: { duplicate: false }, error: null };
      case "mobipedidos_channel_apply_status":
        this.statuses.push(args.p_target);
        return { data: {}, error: null };
      case "mobipedidos_channel_claim_outbox":
        return { data: this.outbox.filter((o) => !o.done), error: null };
      case "mobipedidos_channel_finish_outbox": {
        const row = this.outbox.find((o) => o.outbox_id === args.p_outbox_id)!;
        row.done = args.p_ok ? "delivered" : args.p_retryable ? "retry" : "dead_letter";
        return { data: {}, error: null };
      }
      default:
        return { data: null, error: null };
    }
  }
}

function setup(): { db: FakeDb; channel: FakeChannel; deps: ChannelDeps } {
  const db = new FakeDb();
  const channel = new FakeChannel();
  const deps: ChannelDeps = {
    enabled: true,
    client: () => db,
    adapters: new Map([["ifood", channel]]),
    cronSecret: "segredo-do-cron",
  };
  return { db, channel, deps };
}

const PLACED = {
  externalEventId: "ev-1",
  externalMerchantId: "merchant-a",
  externalOrderId: "ext-1",
  type: "order.placed" as const,
};

Deno.test("grava antes do ack e cria o pedido", async () => {
  const { db, channel, deps } = setup();
  channel.addOrder(ORDER);
  channel.push(PLACED);
  const report = await runTick(deps, db);
  assertEquals(report.acked, 1);
  assertEquals(report.processed, 1);
  assertEquals(db.ingested.length, 1);
  assertEquals(
    db.calls.indexOf("mobipedidos_channel_receive_event") <
      db.calls.indexOf("mobipedidos_channel_ingest_order"),
    true,
  );
});

Deno.test("sem gravar não há ack: o evento volta no próximo poll", async () => {
  const { db, channel, deps } = setup();
  channel.addOrder(ORDER);
  channel.push(PLACED);
  db.failReceive = true;
  await runTick(deps, db);
  assertEquals(channel.acked, []);
  db.failReceive = false;
  const report = await runTick(deps, db);
  assertEquals(report.acked, 1);
  assertEquals(db.ingested.length, 1);
});

Deno.test("evento entregue duas vezes processa uma vez", async () => {
  const { db, channel, deps } = setup();
  channel.addOrder(ORDER);
  channel.push(PLACED);
  channel.push(PLACED);
  const report = await runTick(deps, db);
  assertEquals(report.duplicates, 1);
  assertEquals(db.ingested.length, 1);
});

Deno.test("pedido ainda sem detalhe volta para a fila e entra depois", async () => {
  const { db, channel, deps } = setup();
  channel.addOrder(ORDER, 1);
  channel.push(PLACED);
  const first = await runTick(deps, db);
  assertEquals(first.retried, 1);
  assertEquals(db.ingested.length, 0);
  const second = await runTick(deps, db);
  assertEquals(second.processed, 1);
  assertEquals(db.ingested.length, 1);
});

Deno.test("merchant sem conexão não recebe ack nem processa", async () => {
  const { db, channel, deps } = setup();
  channel.pollEvents = () => Promise.resolve([{ ...PLACED, externalMerchantId: "outra-loja" }]);
  const report = await runTick(deps, db);
  assertEquals(report.unmapped, 1);
  assertEquals(channel.acked, []);
  assertEquals(db.ingested.length, 0);
});

Deno.test("cancelamento do canal vira status canônico", async () => {
  const { db, channel, deps } = setup();
  channel.push({ ...PLACED, externalEventId: "ev-2", type: "order.cancelled", reasonCode: "503" });
  await runTick(deps, db);
  assertEquals(db.statuses, ["cancelled"]);
});

Deno.test("comando de saída: falha temporária repete, recusa vai para dead letter", async () => {
  const { db, channel, deps } = setup();
  const payload = {
    channel: "ifood",
    connection_id: "conn-a",
    external_order_id: "ext-1",
    command: "confirm",
  };
  db.outbox.push({ outbox_id: "o1", payload }, { outbox_id: "o2", payload });
  channel.failNextCommand(new ChannelError("MP-CHANNEL-503-TEMP", true));
  channel.failNextCommand(new ChannelError("MP-CHANNEL-422-REFUSED", false));
  await runTick(deps, db);
  assertEquals(
    db.outbox.map((o) => o.done),
    ["retry", "dead_letter"],
  );
  assertEquals(channel.sent, []);
});

Deno.test("edge desligada recusa tudo", async () => {
  const { deps } = setup();
  const handler = createChannelsHandler({ ...deps, enabled: false });
  const response = await handler(
    new Request("https://x/pedidos-channels/tick", { method: "POST" }),
  );
  assertEquals(response.status, 503);
  await response.body?.cancel();
});

Deno.test("tick exige o segredo do cron", async () => {
  const { deps } = setup();
  const handler = createChannelsHandler(deps);
  const denied = await handler(new Request("https://x/pedidos-channels/tick", { method: "POST" }));
  assertEquals(denied.status, 401);
  await denied.body?.cancel();
  const allowed = await handler(
    new Request("https://x/pedidos-channels/tick", {
      method: "POST",
      headers: { "x-channels-secret": "segredo-do-cron" },
    }),
  );
  assertEquals(allowed.status, 200);
  await allowed.body?.cancel();
});

Deno.test("webhook com assinatura inválida não grava", async () => {
  const { db, deps } = setup();
  const handler = createChannelsHandler(deps);
  const response = await handler(
    new Request("https://x/pedidos-channels/webhook/ifood", {
      method: "POST",
      body: JSON.stringify([PLACED]),
    }),
  );
  assertEquals(response.status, 401);
  await response.body?.cancel();
  assertEquals(db.inbox.size, 0);
});

Deno.test("webhook válido grava e deduplica com o polling", async () => {
  const { db, channel, deps } = setup();
  const handler = createChannelsHandler(deps);
  const post = () =>
    handler(
      new Request("https://x/pedidos-channels/webhook/ifood", {
        method: "POST",
        headers: { "x-fake-signature": channel.webhookSecret },
        body: JSON.stringify([PLACED]),
      }),
    );
  const first = await post();
  assertEquals(first.status, 200);
  await first.body?.cancel();
  const second = await post();
  await second.body?.cancel();
  assertEquals(db.inbox.size, 1);
});
