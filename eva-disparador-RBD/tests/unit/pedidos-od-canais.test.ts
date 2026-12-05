// Adaptador Open Delivery (Order API) do núcleo de canais, contra o fake de Ordering Application.
// Sem rede e sem banco: o banco é um RpcClient em memória com a deduplicação das RPCs reais.
import { beforeEach, describe, expect, it } from "vitest";
import {
  createChannelsHandler,
  type Connection,
  type RpcClient,
  type RpcResult,
  runTick,
} from "../../supabase/functions/pedidos-channels/core";
import {
  clearOdTokenCache,
  mapOdOrder,
  odWebhookShapeOk,
  type OdPartner,
  OpenDeliveryAdapter,
  odSignature,
} from "../../supabase/functions/pedidos-channels/adapters/opendelivery";
import { buildOdOrder, FakeOd } from "../../supabase/functions/pedidos-channels/fake-od";
import { ChannelError, type CanonicalOrder } from "../../supabase/functions/pedidos-channels/ports";

const BASE = "https://od.fake/open-delivery";
const MERCHANT = "merchant-1";
const ORDER_ID = "11111111-1111-4111-8111-111111111111";

const PARTNER: OdPartner = {
  channel_code: "deliverydireto",
  base_url: BASE,
  auth_url: `${BASE}/oauth/token`,
  auth_mode: "client_credentials",
  events_mode: "both",
  app_id: null,
  quirks: {},
};

function adapter(fake: FakeOd, partner: Partial<OdPartner> = {}, secret = "csecret") {
  return new OpenDeliveryAdapter({
    partner: { ...PARTNER, ...partner },
    fetchFn: fake.fetch,
    credentials: () =>
      Promise.resolve({ client_id: "cid", client_secret: secret, webhook_secret: "hook" }),
  });
}

/** Regra do banco (orders_total_check + ingest): o que a RPC aceitaria. */
function dbAccepts(o: CanonicalOrder): boolean {
  const modifiers = (i: CanonicalOrder["items"][number]) =>
    (i.modifiers ?? []).reduce((s, m) => s + m.price_adjustment_cents, 0);
  const items = o.items.reduce((s, i) => s + i.quantity * (i.unit_price_cents + modifiers(i)), 0);
  return (
    items === o.subtotal_cents &&
    o.total_cents ===
      o.subtotal_cents +
        (o.delivery_fee_cents ?? 0) +
        (o.additional_fee_cents ?? 0) -
        (o.discount_cents ?? 0) &&
    o.payment.prepaid_cents + o.payment.pending_cents === o.total_cents
  );
}

beforeEach(() => clearOdTokenCache());

describe("valores do pedido externo fecham com orders_total_check", () => {
  it("desconto + taxa de entrega + taxa de serviço, pago no canal", () => {
    const order = mapOdOrder(
      buildOdOrder({
        id: ORDER_ID,
        items: [
          {
            name: "Pizza",
            quantity: 2,
            unitPrice: 39.9,
            options: [{ name: "Borda", unitPrice: 6.5 }],
          },
          { name: "Suco", quantity: 1, unitPrice: 8.75 },
        ],
        fees: [
          { type: "DELIVERY_FEE", price: 7.9 },
          { type: "SERVICE_FEE", price: 2.5 },
        ],
        discount: 10.1,
      }),
    );
    expect(order.subtotal_cents).toBe(2 * (3990 + 650) + 875);
    expect(order.delivery_fee_cents).toBe(790);
    expect(order.additional_fee_cents).toBe(250);
    expect(order.discount_cents).toBe(1010);
    expect(order.total_cents).toBe(10155 + 790 + 250 - 1010);
    expect(order.payment).toEqual({
      method: "online",
      prepaid_cents: order.total_cents,
      pending_cents: 0,
    });
    expect(dbAccepts(order)).toBe(true);
  });

  it("gorjeta e pedido mínimo entram em additional_fee_cents", () => {
    const order = mapOdOrder(
      buildOdOrder({
        id: ORDER_ID,
        items: [{ name: "Burger", quantity: 1, unitPrice: 20 }],
        fees: [
          { type: "TIP", price: 3 },
          { type: "MIN_ORDER_FEE", price: 1.5 },
        ],
      }),
    );
    expect(order.additional_fee_cents).toBe(450);
    expect(order.delivery_fee_cents).toBe(0);
    expect(dbAccepts(order)).toBe(true);
  });

  it("pago parte no canal e resto na entrega (dinheiro, com troco)", () => {
    const order = mapOdOrder(
      buildOdOrder({
        id: ORDER_ID,
        items: [{ name: "Combo", quantity: 1, unitPrice: 50 }],
        fees: [{ type: "DELIVERY_FEE", price: 5 }],
        pending: 55,
        pendingMethod: "CASH",
        changeFor: 100,
      }),
    );
    expect(order.payment).toEqual({ method: "cash", prepaid_cents: 0, pending_cents: 5500 });
    expect(order.notes).toContain("Troco para R$ 100,00");
    expect(dbAccepts(order)).toBe(true);
  });

  it("pagamento misto: 20 no app e 35 na maquininha", () => {
    const order = mapOdOrder(
      buildOdOrder({
        id: ORDER_ID,
        items: [{ name: "Combo", quantity: 1, unitPrice: 50 }],
        fees: [{ type: "DELIVERY_FEE", price: 5 }],
        pending: 35,
        pendingMethod: "CREDIT",
      }),
    );
    expect(order.payment).toEqual({
      method: "credit_card",
      prepaid_cents: 2000,
      pending_cents: 3500,
    });
    expect(dbAccepts(order)).toBe(true);
  });

  it("preço com 4 casas e ponto flutuante não perde centavo", () => {
    const order = mapOdOrder(
      buildOdOrder({
        id: ORDER_ID,
        items: [{ name: "Açaí", quantity: 3, unitPrice: 12.3 }],
        fees: [{ type: "DELIVERY_FEE", price: 4.1 }],
        discount: 0.3,
      }),
    );
    expect(order.subtotal_cents).toBe(3690);
    expect(order.total_cents).toBe(3690 + 410 - 30);
    expect(dbAccepts(order)).toBe(true);
  });

  it("item por peso (KG) vira uma linha com o total do canal", () => {
    const order = mapOdOrder(
      buildOdOrder({
        id: ORDER_ID,
        items: [{ name: "Self-service", quantity: 0.45, unitPrice: 79.9, unit: "KG" }],
      }),
    );
    expect(order.items).toHaveLength(1);
    expect(order.items[0].quantity).toBe(1);
    expect(order.subtotal_cents).toBe(Math.round(0.45 * 79.9 * 100));
    expect(dbAccepts(order)).toBe(true);
  });

  it("total do app que não bate com as linhas é recusado sem retry", () => {
    const raw = buildOdOrder({ id: ORDER_ID, items: [{ name: "X", quantity: 1, unitPrice: 10 }] });
    (raw.total as { orderAmount: { value: number } }).orderAmount.value = 99;
    expect(() => mapOdOrder(raw)).toThrow(ChannelError);
    try {
      mapOdOrder(raw);
    } catch (error) {
      expect((error as Error).message).toBe("MP-CHANNEL-422-TOTALS");
      expect((error as ChannelError).retryable).toBe(false);
    }
  });

  it("retirada não exige endereço; entrega sem endereço é recusada", () => {
    const takeout = mapOdOrder(
      buildOdOrder({
        id: ORDER_ID,
        type: "TAKEOUT",
        items: [{ name: "X", quantity: 1, unitPrice: 10 }],
      }),
    );
    expect(takeout.order_type).toBe("pickup");
    const raw = buildOdOrder({ id: ORDER_ID, items: [{ name: "X", quantity: 1, unitPrice: 10 }] });
    delete (raw as { delivery?: unknown }).delivery;
    expect(() => mapOdOrder(raw)).toThrow("MP-CHANNEL-400-ORDER");
  });
});

describe("autenticação", () => {
  it("reusa o token e renova em 401", async () => {
    const fake = new FakeOd();
    fake.addOrder(
      buildOdOrder({ id: ORDER_ID, items: [{ name: "X", quantity: 1, unitPrice: 10 }] }),
    );
    const a = adapter(fake);
    await a.fetchOrder(ORDER_ID, { merchantId: MERCHANT });
    await a.fetchOrder(ORDER_ID, { merchantId: MERCHANT });
    expect(fake.tokenRequests).toBe(1);
    fake.forced[`GET /v1/orders/${ORDER_ID}`] = [401];
    await a.fetchOrder(ORDER_ID, { merchantId: MERCHANT });
    expect(fake.tokenRequests).toBe(2);
  });

  it("credencial errada falha sem retry", async () => {
    const fake = new FakeOd();
    await expect(adapter(fake, {}, "errada").pollEvents([MERCHANT])).rejects.toMatchObject({
      message: "MP-CHANNEL-401-AUTH",
      retryable: false,
    });
  });

  it("quirk token_body json e grant próprio", async () => {
    const fake = new FakeOd({ tokenBody: "json", tokenGrant: "app_level_token" });
    const a = adapter(fake, {
      quirks: { token_body: "json", token_grant_type: "app_level_token" },
    });
    await expect(a.pollEvents([MERCHANT])).resolves.toEqual([]);
  });

  it("parceiro sem base_url não roda (retry); assinatura própria não suportada não roda (sem retry)", async () => {
    const fake = new FakeOd();
    await expect(adapter(fake, { base_url: null }).pollEvents([MERCHANT])).rejects.toMatchObject({
      retryable: true,
    });
    await expect(
      adapter(fake, {
        quirks: { request_signature: "keeta_url_query_body_hmac_base64" },
      }).pollEvents([MERCHANT]),
    ).rejects.toMatchObject({ message: "MP-CHANNEL-501-PARTNER_SIGNATURE", retryable: false });
    expect(fake.calls).toHaveLength(0);
  });
});

describe("eventos: polling, ack e webhook", () => {
  it("mapeia eventos e só faz ack do que foi persistido", async () => {
    const fake = new FakeOd();
    const created = fake.pushEvent("CREATED", ORDER_ID);
    fake.pushEvent("CANCELLED", ORDER_ID, { metadata: { code: "SYSTEMIC_ISSUES" } });
    const a = adapter(fake);
    const events = await a.pollEvents([MERCHANT]);
    expect(events.map((e) => e.type)).toEqual(["order.placed", "order.cancelled"]);
    expect(events[0]).toMatchObject({
      externalEventId: created,
      externalMerchantId: MERCHANT,
      externalOrderId: ORDER_ID,
    });
    expect(events[1].reasonCode).toBe("SYSTEMIC_ISSUES");
    await a.ackEvents([created]);
    expect(fake.acked).toEqual([created]);
    expect((await a.pollEvents([MERCHANT])).map((e) => e.externalEventId)).not.toContain(created);
  });

  it("evento mal formado é ignorado, tipo desconhecido vira other", async () => {
    const fake = new FakeOd();
    fake.pushEvent("PICKUP_AREA_ASSIGNED", ORDER_ID);
    const events = await adapter(fake).pollEvents([MERCHANT]);
    expect(events[0].type).toBe("other");
  });

  it("modo app_token consulta com x-polling-merchants quando o quirk pede", async () => {
    const fake = new FakeOd();
    fake.addOrder(
      buildOdOrder({ id: ORDER_ID, items: [{ name: "X", quantity: 1, unitPrice: 1 }] }),
    );
    fake.pushEvent("CREATED", ORDER_ID);
    const a = adapter(fake, { auth_mode: "app_token", quirks: { polling_merchants_header: true } });
    await a.pollEvents([MERCHANT]);
    expect(
      fake.calls.find((c) => c.path === "/v1/events:polling")?.headers.get("x-polling-merchants"),
    ).toBe(MERCHANT);
  });

  it("modo webhook puro não faz polling", async () => {
    const fake = new FakeOd();
    expect(await adapter(fake, { events_mode: "webhook" }).pollEvents([MERCHANT])).toEqual([]);
    expect(fake.calls).toHaveLength(0);
  });

  it("webhook: assinatura HMAC válida passa; inválida, sem cabeçalho e app errado não", async () => {
    const fake = new FakeOd();
    const a = adapter(fake, { app_id: "app-1" });
    const body = JSON.stringify({
      eventId: "e1",
      eventType: "CONFIRMED",
      orderId: ORDER_ID,
      orderURL: "https://x",
      createdAt: "2026-11-08T15:00:00Z",
    });
    const good = new Headers({
      "x-app-id": "app-1",
      "x-app-merchantid": MERCHANT,
      "x-app-signature": await odSignature("hook", body),
    });
    expect((await a.parseWebhook(body, good))?.[0]).toMatchObject({
      type: "order.confirmed",
      externalMerchantId: MERCHANT,
    });
    const bad = new Headers(good);
    bad.set("x-app-signature", await odSignature("outro", body));
    expect(await a.parseWebhook(body, bad)).toBeNull();
    const wrongApp = new Headers(good);
    wrongApp.set("x-app-id", "app-2");
    expect(await a.parseWebhook(body, wrongApp)).toBeNull();
    expect(await a.parseWebhook(body, new Headers())).toBeNull();
    expect(await adapter(fake, { events_mode: "polling" }).parseWebhook(body, good)).toBeNull();
  });
});

describe("comandos de saída", () => {
  async function send(
    command: Parameters<OpenDeliveryAdapter["sendCommand"]>[0],
    partner: Partial<OdPartner> = {},
  ) {
    const fake = new FakeOd();
    fake.addOrder(
      buildOdOrder({ id: ORDER_ID, items: [{ name: "X", quantity: 1, unitPrice: 10 }] }),
    );
    const a = adapter(fake, partner);
    await a.sendCommand(command);
    return fake;
  }
  const base = { merchantId: MERCHANT, externalOrderId: ORDER_ID };

  it("confirm, ready e dispatch usam as rotas da spec", async () => {
    const fake = new FakeOd();
    fake.addOrder(
      buildOdOrder({ id: ORDER_ID, items: [{ name: "X", quantity: 1, unitPrice: 10 }] }),
    );
    const a = adapter(fake);
    await a.sendCommand({ ...base, command: "confirm", orderId: "0042" });
    await a.sendCommand({ ...base, command: "start_preparation" });
    await a.sendCommand({ ...base, command: "ready" });
    await a.sendCommand({ ...base, command: "dispatch" });
    expect(fake.statusPosts.map((p) => p.action)).toEqual([
      "confirm",
      "preparing",
      "readyForPickup",
      "dispatch",
    ]);
    expect(fake.statusPosts[0].body).toMatchObject({ orderExternalCode: "0042" });
  });

  it("quirk send_preparing=false não chama /preparing", async () => {
    const fake = await send(
      { ...base, command: "start_preparation" },
      { quirks: { send_preparing: false } },
    );
    expect(fake.statusPosts).toEqual([]);
  });

  it("cancelamento exige motivo da spec e manda requestCancellation", async () => {
    const fake = await send({ ...base, command: "cancel", reasonCode: "UNAVAILABLE_ITEM" });
    expect(fake.statusPosts[0]).toMatchObject({
      action: "requestCancellation",
      body: { code: "UNAVAILABLE_ITEM", mode: "MANUAL" },
    });
    await expect(
      send({ ...base, command: "cancel", reasonCode: "INVENTADO" }),
    ).rejects.toMatchObject({
      retryable: false,
    });
  });

  it("422 em comando repetido: erro sem retry, ou sucesso com o quirk", async () => {
    const fake = new FakeOd();
    fake.addOrder(
      buildOdOrder({ id: ORDER_ID, items: [{ name: "X", quantity: 1, unitPrice: 10 }] }),
    );
    fake.forced[`POST /v1/orders/${ORDER_ID}/confirm`] = [422, 422];
    await expect(adapter(fake).sendCommand({ ...base, command: "confirm" })).rejects.toMatchObject({
      message: "MP-CHANNEL-422-REJECTED",
      retryable: false,
    });
    await expect(
      adapter(fake, { quirks: { repeat_status_conflict_ok: true } }).sendCommand({
        ...base,
        command: "confirm",
      }),
    ).resolves.toBeUndefined();
  });

  it("5xx e 429 são retentáveis", async () => {
    const fake = new FakeOd();
    fake.addOrder(
      buildOdOrder({ id: ORDER_ID, items: [{ name: "X", quantity: 1, unitPrice: 10 }] }),
    );
    fake.forced[`POST /v1/orders/${ORDER_ID}/ready` + "ForPickup"] = [503, 429];
    const a = adapter(fake);
    await expect(a.sendCommand({ ...base, command: "ready" })).rejects.toMatchObject({
      retryable: true,
    });
    await expect(a.sendCommand({ ...base, command: "ready" })).rejects.toMatchObject({
      retryable: true,
    });
  });

  it("pedido ainda inexistente: fetchOrder sinaliza notFound para tentar de novo", async () => {
    const fake = new FakeOd();
    await expect(
      adapter(fake).fetchOrder(ORDER_ID, { merchantId: MERCHANT }),
    ).rejects.toMatchObject({
      notFound: true,
      retryable: true,
    });
  });
});

// Banco em memória: mesma deduplicação das RPCs (evento por conexão, pedido por loja+canal+id).
class MemoryDb implements RpcClient {
  inbox = new Map<string, { id: string; status: string; event: Record<string, unknown> }>();
  ingested = new Map<string, CanonicalOrder>();
  ingestCalls = 0;
  signals: { kind: unknown; code: unknown }[] = [];
  statuses: Record<string, unknown>[] = [];
  outbox: { outbox_id: string; payload: Record<string, unknown>; done?: boolean }[] = [];
  readonly connection: Connection = {
    connection_id: "conn-1",
    restaurant_id: "rest-1",
    channel_code: "deliverydireto",
    external_merchant_id: MERCHANT,
    status: "active",
  };

  rpc(fn: string, args: Record<string, unknown>): PromiseLike<RpcResult> {
    return Promise.resolve(this.handle(fn, args));
  }

  private handle(fn: string, args: Record<string, unknown>): RpcResult {
    const ok = (data: unknown): RpcResult => ({ data, error: null });
    switch (fn) {
      case "mobipedidos_channel_list_connections":
        return ok([this.connection]);
      case "mobipedidos_channel_receive_event": {
        const event = args.p_event as { external_event_id: string };
        const duplicate = this.inbox.has(event.external_event_id);
        if (!duplicate) {
          this.inbox.set(event.external_event_id, {
            id: `ib-${this.inbox.size}`,
            status: "received",
            event: args.p_event as Record<string, unknown>,
          });
        }
        return ok({ duplicate });
      }
      case "mobipedidos_channel_claim_events": {
        const claimed = [...this.inbox.values()].filter((e) => e.status === "received");
        for (const e of claimed) e.status = "processing";
        return ok(
          claimed.map((e) => ({
            inbox_id: e.id,
            connection_id: this.connection.connection_id,
            channel_code: this.connection.channel_code,
            external_order_id: e.event.external_order_id,
            event_type: e.event.event_type,
            external_status: e.event.external_status,
            payload: e.event.payload,
          })),
        );
      }
      case "mobipedidos_channel_finish_event": {
        for (const e of this.inbox.values()) {
          if (e.id === args.p_inbox_id) e.status = String(args.p_outcome);
        }
        return ok(null);
      }
      case "mobipedidos_channel_ingest_order": {
        this.ingestCalls += 1;
        const order = args.p_order as CanonicalOrder;
        const duplicate = this.ingested.has(order.external_order_id);
        if (!duplicate) {
          if (!dbAccepts(order)) return { data: null, error: { message: "MP-CHANNEL-422-TOTALS" } };
          this.ingested.set(order.external_order_id, order);
        }
        return ok({ duplicate });
      }
      case "mobipedidos_channel_record_signal":
        this.signals.push({ kind: args.p_kind, code: args.p_error_code });
        return ok(null);
      case "mobipedidos_channel_apply_status":
        this.statuses.push(args);
        return ok({ outcome: "applied" });
      case "mobipedidos_channel_claim_outbox":
        return ok(this.outbox.filter((o) => !o.done));
      case "mobipedidos_channel_finish_outbox": {
        const item = this.outbox.find((o) => o.outbox_id === args.p_outbox_id);
        if (item && args.p_ok) item.done = true;
        return ok(null);
      }
      default:
        return ok(null);
    }
  }
}

describe("ponta a ponta no motor de canais", () => {
  function setup() {
    const fake = new FakeOd();
    fake.addOrder(
      buildOdOrder({
        id: ORDER_ID,
        items: [{ name: "Pizza", quantity: 1, unitPrice: 40, externalCode: "sku-1" }],
        fees: [
          { type: "DELIVERY_FEE", price: 6 },
          { type: "SERVICE_FEE", price: 2 },
        ],
        discount: 5,
      }),
    );
    const db = new MemoryDb();
    const deps = {
      enabled: true,
      client: () => db,
      adapters: new Map([["deliverydireto", adapter(fake)]]),
      cronSecret: "s",
    };
    return { fake, db, deps };
  }

  it("CREATED vira pedido uma vez só, mesmo com o evento repetido e o ack perdido", async () => {
    const { fake, db, deps } = setup();
    fake.pushEvent("CREATED", ORDER_ID);
    const first = await runTick(deps, db);
    expect(first).toMatchObject({ polled: 1, acked: 1, processed: 1, duplicates: 0 });
    expect(db.ingested.size).toBe(1);
    expect(db.ingested.get(ORDER_ID)?.total_cents).toBe(4300);

    // Ack perdido: o app devolve o mesmo evento (mesmo eventId) no próximo polling.
    const again = fake.pushEvent("CREATED", ORDER_ID);
    fake.pushEvent("CONFIRMED", ORDER_ID);
    (db.inbox.get(again) ?? { status: "x" }).status = "processed";
    await runTick(deps, db);
    expect(db.ingested.size).toBe(1);
    expect(db.statuses.map((s) => s.p_target)).toContain("confirmed");
  });

  it("comando de saída do outbox chega ao app com a loja da conexão", async () => {
    const { fake, db, deps } = setup();
    db.outbox.push({
      outbox_id: "ob-1",
      payload: {
        channel: "deliverydireto",
        connection_id: "conn-1",
        order_id: "order-local",
        external_order_id: ORDER_ID,
        command: "confirm",
      },
    });
    const report = await runTick(deps, db);
    expect(report.commandsSent).toBe(1);
    expect(fake.statusPosts[0]).toMatchObject({
      orderId: ORDER_ID,
      action: "confirm",
      body: { orderExternalCode: "order-local" },
    });
  });

  it("grava sinais: pedido novo, consulta ok e erro com código", async () => {
    const { fake, db, deps } = setup();
    fake.pushEvent("CREATED", ORDER_ID);
    await runTick(deps, db);
    expect(db.signals.map((x) => x.kind)).toContain("order");
    expect(db.signals.map((x) => x.kind)).toContain("polled");

    db.signals.length = 0;
    fake.forced["GET /v1/events:polling"] = [503];
    await runTick(deps, db);
    expect(db.signals).toContainEqual({ kind: "error", code: "MP-CHANNEL-503-UPSTREAM" });
  });

  it("webhook sem cabeçalhos de loja e assinatura não toca o banco", async () => {
    const { db, deps } = setup();
    let refreshed = 0;
    const handler = createChannelsHandler({
      ...deps,
      refreshAdapters: () => {
        refreshed += 1;
        return Promise.resolve();
      },
      webhookPrecheck: (_channel, headers) => odWebhookShapeOk(headers),
    });
    const call = (headers: Record<string, string>) =>
      handler(
        new Request("https://x/pedidos-channels/webhook/deliverydireto", {
          method: "POST",
          headers,
          body: "{}",
        }),
      );
    expect((await call({})).status).toBe(401);
    expect((await call({ "x-app-merchantid": MERCHANT, "x-app-signature": "curta" })).status).toBe(
      401,
    );
    expect(refreshed).toBe(0);
    expect(db.ingested.size).toBe(0);
    const valid = { "x-app-merchantid": MERCHANT, "x-app-signature": "a".repeat(64) };
    await call(valid);
    expect(refreshed).toBe(1);
  });
});
