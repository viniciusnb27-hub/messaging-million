import { createHmac } from "node:crypto";
import { describe, expect, it } from "vitest";
import {
  createLogisticsHandler,
  createMemoryLimiter,
  type LogisticsDeps,
  type RpcClient,
  type RpcResult,
} from "../../supabase/functions/pedidos-logistics/core";
import { FakeLogisticService } from "../../supabase/functions/pedidos-logistics/fake";
import {
  buildDeliveryOrder,
  DELIVERY_EVENTS,
  eventDedupeKey,
  OdClient,
  OdError,
  signBody,
  verifySignature,
  type AttemptContext,
} from "../../supabase/functions/pedidos-logistics/od";

const BASE = "https://freemobi.fake/v1";
const FN = "https://eva.example.test/functions/v1/pedidos-logistics";
const STORE_A = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa";
const STORE_B = "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb";
const ORDER = "cccccccc-cccc-4ccc-8ccc-cccccccccccc";
const SECRET_A = "secret-a-super-long-0001";
const SECRET_B = "secret-b-super-long-0002";
const PHONE = "11987654321";

type Handler = (args: Record<string, unknown>) => RpcResult | Promise<RpcResult>;
const ok = (data: unknown): RpcResult => ({ data, error: null });
const err = (message: string): RpcResult => ({ data: null, error: { message } });

function rpcDouble(handlers: Record<string, Handler>) {
  const calls: Array<{ fn: string; args: Record<string, unknown> }> = [];
  const client: RpcClient = {
    rpc: async (fn, args) => {
      calls.push({ fn, args });
      const h = handlers[fn];
      return h ? await h(args) : ok(null);
    },
  };
  return { client, calls, count: (fn: string) => calls.filter((c) => c.fn === fn).length };
}

const profile = {
  pickup_address: {
    street: "Rua A",
    number: "10",
    district: "Centro",
    city: "Recife",
    state: "pe",
    postal_code: "50000000",
  },
  pickup_instructions: "Balcão",
  vehicle_types: ["MOTORBIKE_BAG"],
  container: "THERMIC",
  container_size: "MEDIUM",
  default_weight_grams: 1500,
  pickup_limit_minutes: 20,
  delivery_limit_minutes: 60,
  return_to_merchant: false,
  can_combine: false,
  additional_price_percentual: 0,
};

const address = {
  postal_code: "50030-000",
  street: "Rua B",
  number: "99",
  neighborhood: "Boa Vista",
  city: "Recife",
  state: "PE",
  complement: "ap 2",
};

function attemptContext(
  over: Partial<AttemptContext["order"]> = {},
  phone: string | null = PHONE,
): AttemptContext {
  return {
    dispatch_id: "dddddddd-dddd-4ddd-8ddd-dddddddddddd",
    attempt_no: 1,
    restaurant_id: STORE_A,
    order: {
      id: ORDER,
      number: "1042",
      created_at: "2026-11-06T15:00:00Z",
      total_cents: 5890,
      delivery_fee_cents: 890,
      payment_method: "cash",
      payment_status: "pending",
      customer_name: "Maria",
      notes: null,
      delivery_address: address,
      ...over,
    },
    phone,
    items: [{ name: "Pizza", quantity: 2 }],
    merchant: { id: STORE_A, name: "Pizzaria" },
    profile,
  };
}

function build(over: Partial<LogisticsDeps> = {}, handlers: Record<string, Handler> = {}) {
  const service = rpcDouble({
    od_service_restaurant_for_webhook: (a) =>
      a.p_merchant_id === STORE_A
        ? ok({ found: true, restaurant_id: STORE_A, client_secret: SECRET_A })
        : a.p_merchant_id === STORE_B
          ? ok({ found: true, restaurant_id: STORE_B, client_secret: SECRET_B })
          : ok({ found: false }),
    od_service_apply_event: () => ok({ duplicate: false, applied: true }),
    od_service_get_credentials: () => ok({ client_id: "cid", client_secret: SECRET_A }),
    ...handlers,
  });
  const user = rpcDouble({});
  const logs: unknown[] = [];
  const handleRef: { current?: (req: Request) => Promise<Response> } = {};
  const fake = new FakeLogisticService({
    baseUrl: BASE,
    clientId: "cid",
    clientSecret: SECRET_A,
    merchantId: STORE_A,
    deliver: (path, headers, body) =>
      handleRef.current!(new Request(`${FN}${path}`, { method: "POST", headers, body })),
  });
  const deps: LogisticsDeps = {
    enabled: true,
    service: () => service.client,
    user: () => user.client,
    fetchFn: fake.fetch,
    baseUrl: BASE,
    allowedOrigins: ["https://app.example.test"],
    sweepSecret: "sweep-secret",
    quoteLimiter: createMemoryLimiter(100, 60_000),
    quoteSlugLimiter: createMemoryLimiter(100, 60_000),
    log: (e) => logs.push(e),
    ...over,
  };
  const handle = createLogisticsHandler(deps);
  handleRef.current = handle;
  return { handle, plain: handle, service, user, fake, logs, deps };
}

const post = (path: string, body: unknown, headers: Record<string, string> = {}) =>
  new Request(`${FN}${path}`, {
    method: "POST",
    headers: { "content-type": "application/json", ...headers },
    body: JSON.stringify(body),
  });

describe("HMAC X-App-Signature", () => {
  it("bate com HMAC SHA256 hex minúsculo do node:crypto", async () => {
    const body = '{"a":1}';
    expect(await signBody("k", body)).toBe(createHmac("sha256", "k").update(body).digest("hex"));
  });

  it("rejeita assinatura errada, segredo errado, corpo alterado e ausência", async () => {
    const body = '{"orderId":"x"}';
    const sig = await signBody("k", body);
    expect(await verifySignature("k", body, sig)).toBe(true);
    expect(await verifySignature("k", body, sig.toUpperCase())).toBe(true);
    expect(await verifySignature("outro", body, sig)).toBe(false);
    expect(await verifySignature("k", body + " ", sig)).toBe(false);
    expect(await verifySignature("k", body, "deadbeef")).toBe(false);
    expect(await verifySignature("k", body, null)).toBe(false);
    expect(await verifySignature(null, body, sig)).toBe(false);
  });
});

describe("webhook deliveryUpdate", () => {
  it("HMAC errado devolve 403 e não aplica o evento", async () => {
    const t = build();
    // A entrega precisa existir no fake para montar o corpo.
    await t.fake.fetch("https://freemobi.fake/oauth/token", {
      method: "POST",
      headers: { "content-type": "application/x-www-form-urlencoded" },
      body: "grant_type=client_credentials&client_id=cid&client_secret=" + SECRET_A,
    });
    const token = [...t.fake.tokens][0];
    await t.fake.fetch(`${BASE}/logistics/delivery`, {
      method: "POST",
      headers: { authorization: `Bearer ${token}`, "content-type": "application/json" },
      body: JSON.stringify({
        orderId: ORDER,
        orderDisplayId: "1",
        merchant: { id: STORE_A, name: "P" },
        customerName: "M",
      }),
    });
    const res = await t.fake.send(ORDER, "ACCEPTED", {}, { secret: "chave-errada" });
    expect(res.status).toBe(403);
    expect(t.service.count("od_service_apply_event")).toBe(0);
  });

  async function seeded() {
    const t = build();
    await t.fake.fetch("https://freemobi.fake/oauth/token", {
      method: "POST",
      headers: { "content-type": "application/x-www-form-urlencoded" },
      body: "grant_type=client_credentials&client_id=cid&client_secret=" + SECRET_A,
    });
    const token = [...t.fake.tokens][0];
    await t.fake.fetch(`${BASE}/logistics/delivery`, {
      method: "POST",
      headers: { authorization: `Bearer ${token}`, "content-type": "application/json" },
      body: JSON.stringify({
        orderId: ORDER,
        orderDisplayId: "1",
        merchant: { id: STORE_A, name: "P" },
        customerName: "M",
      }),
    });
    return t;
  }

  it("os 13 eventos da especificação chegam assinados e viram apply_event", async () => {
    const t = await seeded();
    expect(DELIVERY_EVENTS).toHaveLength(13);
    for (const type of DELIVERY_EVENTS) {
      const res = await t.fake.send(
        ORDER,
        type,
        {},
        { at: new Date(Date.UTC(2026, 10, 6, 15, DELIVERY_EVENTS.indexOf(type))) },
      );
      expect(res.status, type).toBe(200);
    }
    const types = t.service.calls
      .filter((c) => c.fn === "od_service_apply_event")
      .map((c) => (c.args.p_event as any).event.type);
    expect(types).toEqual([...DELIVERY_EVENTS]);
    expect(
      t.service.calls.every(
        (c) => c.fn !== "od_service_apply_event" || c.args.p_restaurant_id === STORE_A,
      ),
    ).toBe(true);
  });

  it("evento repetido gera a mesma chave de dedupe; evento diferente, chave diferente", async () => {
    const t = await seeded();
    const raw = JSON.stringify(t.fake.eventBody(ORDER, "ORDER_PICKED"));
    await t.fake.sendRaw(raw);
    await t.fake.sendRaw(raw);
    const keys = t.service.calls
      .filter((c) => c.fn === "od_service_apply_event")
      .map((c) => c.args.p_dedupe_key);
    expect(keys).toHaveLength(2);
    expect(keys[0]).toBe(keys[1]);
    const other = JSON.stringify(t.fake.eventBody(ORDER, "ORDER_DELIVERED"));
    await t.fake.sendRaw(other);
    const k3 = t.service.calls.filter((c) => c.fn === "od_service_apply_event")[2].args
      .p_dedupe_key;
    expect(k3).not.toBe(keys[0]);
    expect(await eventDedupeKey(JSON.parse(raw))).toBe(keys[0]);
  });

  it("fora de ordem: o handler repassa todos; a ordem é decidida no banco e a resposta continua 200", async () => {
    const t = await seeded();
    const delivered = JSON.stringify(
      t.fake.eventBody(ORDER, "ORDER_DELIVERED", {}, new Date("2026-11-06T15:30:00Z")),
    );
    const picked = JSON.stringify(
      t.fake.eventBody(ORDER, "ORDER_PICKED", {}, new Date("2026-11-06T15:10:00Z")),
    );
    expect((await t.fake.sendRaw(delivered)).status).toBe(200);
    expect((await t.fake.sendRaw(picked)).status).toBe(200);
    expect(t.service.count("od_service_apply_event")).toBe(2);
  });

  it("isolamento: corpo da loja B assinado com o segredo da A é recusado; loja desconhecida responde igual", async () => {
    const t = await seeded();
    const raw = JSON.stringify(t.fake.eventBody(ORDER, "ACCEPTED"));
    const wrongStore = await t.handle(
      new Request(`${FN}/deliveryUpdate`, {
        method: "POST",
        headers: { "x-app-merchantid": STORE_B, "x-app-signature": await signBody(SECRET_A, raw) },
        body: raw,
      }),
    );
    const unknown = await t.handle(
      new Request(`${FN}/deliveryUpdate`, {
        method: "POST",
        headers: {
          "x-app-merchantid": "eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee",
          "x-app-signature": await signBody(SECRET_A, raw),
        },
        body: raw,
      }),
    );
    expect(wrongStore.status).toBe(403);
    expect(unknown.status).toBe(403);
    expect(await wrongStore.text()).toBe(await unknown.text());
    expect(t.service.count("od_service_apply_event")).toBe(0);
  });

  it("loja certa mas pedido de outra loja: o banco recusa (404) e o webhook não vira 200", async () => {
    const t = build({}, { od_service_apply_event: () => err("MP-DELIVERY-404-NOT_FOUND") });
    const res = await t.handle(
      new Request(`${FN}/deliveryUpdate`, {
        method: "POST",
        headers: { "x-app-merchantid": STORE_A, "x-app-signature": await signBody(SECRET_A, "{}") },
        body: "{}",
      }),
    );
    expect(res.status).toBe(400);
    const raw = JSON.stringify({
      deliveryId: "x",
      orderId: ORDER,
      event: { type: "ACCEPTED", datetime: "2026-11-06T15:00:00Z" },
    });
    const res2 = await t.handle(
      new Request(`${FN}/deliveryUpdate`, {
        method: "POST",
        headers: { "x-app-merchantid": STORE_A, "x-app-signature": await signBody(SECRET_A, raw) },
        body: raw,
      }),
    );
    expect(res2.status).toBe(404);
  });

  it("evento fora da lista da especificação é 400", async () => {
    const t = build();
    const raw = JSON.stringify({
      deliveryId: "x",
      orderId: ORDER,
      event: { type: "TELEPORTED", datetime: "2026-11-06T15:00:00Z" },
    });
    const res = await t.handle(
      new Request(`${FN}/deliveryUpdate`, {
        method: "POST",
        headers: { "x-app-merchantid": STORE_A, "x-app-signature": await signBody(SECRET_A, raw) },
        body: raw,
      }),
    );
    expect(res.status).toBe(400);
    expect(t.service.count("od_service_apply_event")).toBe(0);
  });
});

describe("cotação no checkout", () => {
  const quoteBody = { slug: "pizzaria", subtotal_cents: 4000, address };
  const ctx = (extra: Record<string, unknown> = {}) =>
    ok({
      enabled: true,
      restaurant_id: STORE_A,
      restaurant_name: "Pizzaria",
      fallback_mode: "zone",
      quote_ttl_seconds: 300,
      has_credentials: true,
      profile,
      ...extra,
    });

  it("cotação válida guarda o id e devolve o frete da Freemobi", async () => {
    const t = build(
      {},
      {
        od_service_quote_context: () => ctx(),
        od_service_store_quote: (a) =>
          ok({
            delivery_quote_id: "q-1",
            fee_cents: a.p_fee_cents,
            eta_minutes: a.p_eta_minutes,
            expires_at: "2026-11-06T15:05:00Z",
          }),
      },
    );
    const res = await t.plain(post("/quote", quoteBody));
    const body = await res.json();
    expect(res.status).toBe(200);
    expect(body).toMatchObject({
      mode: "quote",
      delivery_quote_id: "q-1",
      fee_cents: 890,
      eta_minutes: 35,
    });
    expect(t.service.calls.find((c) => c.fn === "od_service_store_quote")!.args).toMatchObject({
      p_address: { postal_code: "50030-000", number: "99" },
    });
  });

  it("Freemobi fora do ar: plano B pela zona da loja, sem guardar cotação", async () => {
    const t = build(
      {},
      { od_service_quote_context: () => ctx(), od_service_store_quote: () => ok({}) },
    );
    t.fake.down = true;
    // O handler "plain" usa o fake sem webhook; derruba o mesmo.
    const down = new FakeLogisticService({
      baseUrl: BASE,
      clientId: "cid",
      clientSecret: SECRET_A,
      merchantId: STORE_A,
      deliver: async () => new Response(),
    });
    down.down = true;
    const h = createLogisticsHandler({ ...t.deps, fetchFn: down.fetch });
    const res = await h(post("/quote", quoteBody));
    expect(await res.json()).toEqual({ mode: "zone", reason: "unavailable" });
    expect(t.service.count("od_service_store_quote")).toBe(0);
  });

  it("Freemobi fora do ar com loja 'só retirada': devolve pickup_only", async () => {
    const t = build({}, { od_service_quote_context: () => ctx({ fallback_mode: "pickup_only" }) });
    const down = new FakeLogisticService({
      baseUrl: BASE,
      clientId: "cid",
      clientSecret: SECRET_A,
      merchantId: STORE_A,
      deliver: async () => new Response(),
    });
    down.down = true;
    const h = createLogisticsHandler({ ...t.deps, fetchFn: down.fetch });
    expect(await (await h(post("/quote", quoteBody))).json()).toEqual({
      mode: "pickup_only",
      reason: "unavailable",
    });
  });

  it("loja sem zona ativa: só retirada, com ou sem Freemobi, e a Freemobi nem é chamada", async () => {
    for (const mode of ["zone", "pickup_only"]) {
      const t = build(
        {},
        {
          od_service_quote_context: () => ctx({ fallback_mode: mode, zone_fee_cents: null }),
        },
      );
      const res = await t.handle(post("/quote", quoteBody));
      expect(await res.json()).toEqual({ mode: "pickup_only", reason: "no_zone" });
      expect(t.fake.calls).toHaveLength(0);
      expect(t.service.count("od_service_store_quote")).toBe(0);
    }
  });

  it("sem motoboy disponível ou sem credencial: plano B; entrega desligada: disabled", async () => {
    const t = build({}, { od_service_quote_context: () => ctx() });
    t.fake.noVehicle = true;
    expect(await (await t.handle(post("/quote", quoteBody))).json()).toEqual({
      mode: "zone",
      reason: "no_vehicle",
    });
    const t2 = build({}, { od_service_quote_context: () => ctx({ has_credentials: false }) });
    expect(await (await t2.handle(post("/quote", quoteBody))).json()).toEqual({
      mode: "zone",
      reason: "not_configured",
    });
    const t3 = build({}, { od_service_quote_context: () => ok({ enabled: false }) });
    expect(await (await t3.handle(post("/quote", quoteBody))).json()).toEqual({ mode: "disabled" });
  });

  it("payload inválido é 400; excesso de chamadas é 429", async () => {
    const t = build(
      { quoteLimiter: createMemoryLimiter(1, 60_000) },
      { od_service_quote_context: () => ctx() },
    );
    expect((await t.handle(post("/quote", { slug: "x" }))).status).toBe(400);
    const r = await t.handle(post("/quote", { slug: "x" }));
    expect(r.status).toBe(429);
  });

  it("CORS só para origem permitida", async () => {
    const t = build();
    const res = await t.handle(
      new Request(`${FN}/quote`, { method: "OPTIONS", headers: { origin: "https://evil.test" } }),
    );
    expect(res.headers.get("access-control-allow-origin")).toBeNull();
    const res2 = await t.handle(
      new Request(`${FN}/quote`, {
        method: "OPTIONS",
        headers: { origin: "https://app.example.test" },
      }),
    );
    expect(res2.headers.get("access-control-allow-origin")).toBe("https://app.example.test");
  });
});

describe("despacho (usuário) e segredo", () => {
  const dispatchHandlers: Record<string, Handler> = {
    od_service_prepare_attempt: () => ok({ skip: false, ...attemptContext() }),
    od_service_record_sent: () => ok({ state: "pending" }),
    od_service_record_failure: () => ok({ changed: true }),
  };
  const userReq = (path: string, body: unknown) =>
    new Request(`${FN}${path}`, {
      method: path === "/credentials" ? "PUT" : "POST",
      headers: { "content-type": "application/json", authorization: "Bearer user.jwt.token" },
      body: JSON.stringify(body),
    });

  it("botão: grava a tentativa como o usuário e chama a Freemobi depois; telefone vai ao motoboy e não volta na resposta", async () => {
    const t = build({}, dispatchHandlers);
    t.user.client.rpc = (async (fn: string, args: Record<string, unknown>) => {
      t.user.calls.push({ fn, args });
      return ok({
        dispatch_id: "dddddddd-dddd-4ddd-8ddd-dddddddddddd",
        attempt_no: 1,
        state: "requested",
        restaurant_id: STORE_A,
        order_id: ORDER,
      });
    }) as RpcClient["rpc"];
    const res = await t.handle(
      userReq("/dispatch", { order_id: ORDER, idempotency_key: "k".repeat(18) }),
    );
    const text = await res.text();
    expect(res.status).toBe(200);
    expect(JSON.parse(text)).toMatchObject({ state: "pending", error: null });
    expect(text).not.toContain(PHONE);
    expect(text).not.toContain(SECRET_A);
    const sent = t.fake.lastDeliveryBody()!;
    expect(sent.customerPhone).toBe(PHONE);
    expect(sent.orderId).toBe(ORDER);
    expect(t.user.calls[0].fn).toBe("mobipedidos_od_request_dispatch");
  });

  it("Freemobi fora do ar no despacho: tentativa vira request_failed e o pedido não se perde", async () => {
    const t = build({}, dispatchHandlers);
    t.user.client.rpc = (async () =>
      ok({
        dispatch_id: "dddddddd-dddd-4ddd-8ddd-dddddddddddd",
        attempt_no: 1,
        state: "requested",
        restaurant_id: STORE_A,
        order_id: ORDER,
      })) as RpcClient["rpc"];
    const down = new FakeLogisticService({
      baseUrl: BASE,
      clientId: "cid",
      clientSecret: SECRET_A,
      merchantId: STORE_A,
      deliver: async () => new Response(),
    });
    down.down = true;
    const h = createLogisticsHandler({ ...t.deps, fetchFn: down.fetch });
    const res = await h(userReq("/dispatch", { order_id: ORDER, idempotency_key: "k".repeat(18) }));
    expect(res.status).toBe(200);
    expect(await res.json()).toMatchObject({ state: "request_failed", error: "UNAVAILABLE" });
    expect(
      t.service.calls.find((c) => c.fn === "od_service_record_failure")!.args.p_error_code,
    ).toBe("UNAVAILABLE");
  });

  it("sem JWT: 401; papel sem permissão: o erro do banco vira 403 e a Freemobi nem é chamada", async () => {
    const t = build({}, dispatchHandlers);
    expect(
      (await t.handle(post("/dispatch", { order_id: ORDER, idempotency_key: "k" }))).status,
    ).toBe(401);
    t.user.client.rpc = (async () => err("MP-DELIVERY-403-FORBIDDEN")) as RpcClient["rpc"];
    const res = await t.handle(
      userReq("/dispatch", { order_id: ORDER, idempotency_key: "k".repeat(18) }),
    );
    expect(res.status).toBe(403);
    expect(t.fake.calls.filter((c) => c.path.includes("logistics"))).toHaveLength(0);
  });

  it("credenciais: dono grava no cofre; resposta nunca ecoa o segredo; sem permissão não grava", async () => {
    const t = build();
    t.user.client.rpc = (async () => ok({ authorized: true })) as RpcClient["rpc"];
    const secret = "s".repeat(19);
    const res = await t.handle(
      userReq("/credentials", { restaurant_id: STORE_A, client_id: "cid", client_secret: secret }),
    );
    const text = await res.text();
    expect(res.status).toBe(200);
    expect(text).not.toContain(secret);
    expect(
      t.service.calls.find((c) => c.fn === "od_service_put_credentials")!.args.p_client_secret,
    ).toBe(secret);

    const denied = build();
    denied.user.client.rpc = (async () => err("MP-DELIVERY-403-FORBIDDEN")) as RpcClient["rpc"];
    const res2 = await denied.handle(
      userReq("/credentials", { restaurant_id: STORE_A, client_id: "cid", client_secret: secret }),
    );
    expect(res2.status).toBe(403);
    expect(denied.service.count("od_service_put_credentials")).toBe(0);
  });

  it("segredo e telefone não aparecem em log nem em respostas de erro", async () => {
    const t = build({}, dispatchHandlers);
    t.user.client.rpc = (async () =>
      ok({
        dispatch_id: "dddddddd-dddd-4ddd-8ddd-dddddddddddd",
        attempt_no: 1,
        state: "requested",
        restaurant_id: STORE_A,
        order_id: ORDER,
      })) as RpcClient["rpc"];
    t.fake.rejectNextDelivery = 422;
    const res = await t.handle(
      userReq("/dispatch", { order_id: ORDER, idempotency_key: "k".repeat(18) }),
    );
    const blob = JSON.stringify([await res.text(), t.logs]);
    expect(blob).not.toContain(SECRET_A);
    expect(blob).not.toContain(PHONE);
  });

  it("sweep exige o segredo do worker", async () => {
    const t = build(
      {},
      { od_service_pending_attempts: () => ok([]), od_service_purge_contacts: () => ok(0) },
    );
    expect((await t.handle(post("/sweep", {}))).status).toBe(403);
    expect((await t.handle(post("/sweep", {}, { "x-sweep-secret": "errado" }))).status).toBe(403);
    const ok2 = await t.handle(post("/sweep", {}, { "x-sweep-secret": "sweep-secret" }));
    expect(ok2.status).toBe(200);
  });

  it("flag desligada: 503 em qualquer rota", async () => {
    const t = build({ enabled: false });
    expect((await t.handle(post("/quote", {}))).status).toBe(503);
    expect((await t.handle(post("/deliveryUpdate", {}))).status).toBe(503);
  });
});

describe("mapeamento Open Delivery", () => {
  it("DeliveryOrder tem todos os campos obrigatórios da especificação", () => {
    const body = buildDeliveryOrder(attemptContext()) as Record<string, any>;
    for (const f of [
      "orderId",
      "orderDisplayId",
      "merchant",
      "pickupAddress",
      "returnToMerchant",
      "canCombine",
      "deliveryAddress",
      "customerName",
      "vehicle",
      "limitTimes",
      "totalOrderPrice",
      "totalWeight",
      "payments",
    ]) {
      expect(body[f], f).not.toBeUndefined();
    }
    expect(body.merchant.id.length).toBeGreaterThanOrEqual(36);
    expect(body.pickupAddress).toMatchObject({
      country: "BR",
      state: "BR-PE",
      postalCode: "50000-000",
    });
    expect(body.deliveryAddress).toMatchObject({ district: "Boa Vista", postalCode: "50030-000" });
    expect(body.totalOrderPrice).toEqual({ value: 58.9, currency: "BRL" });
    expect(body.orderDeliveryFee).toEqual({ value: 8.9, currency: "BRL" });
    expect(body.vehicle).toEqual({
      type: ["MOTORBIKE_BAG"],
      container: "THERMIC",
      containerSize: "MEDIUM",
    });
    expect(body.limitTimes).toMatchObject({ pickupLimit: 20, deliveryLimit: 60 });
  });

  it("pagamento na entrega vai em payments; pago no site vai ONLINE; sem telefone não envia a chave", () => {
    expect((buildDeliveryOrder(attemptContext()) as any).payments).toEqual({
      method: "OFFLINE",
      wirelessPos: false,
      offlineMethod: [{ type: "CASH", amount: { value: 58.9, currency: "BRL" } }],
    });
    expect(
      (buildDeliveryOrder(attemptContext({ payment_method: "credit_card" })) as any).payments,
    ).toMatchObject({ wirelessPos: true, offlineMethod: [{ type: "CREDIT" }] });
    expect(
      (buildDeliveryOrder(attemptContext({ payment_method: "pix", payment_status: "paid" })) as any)
        .payments,
    ).toEqual({ method: "ONLINE" });
    expect("customerPhone" in buildDeliveryOrder(attemptContext({}, null))).toBe(false);
  });
});

describe("cliente OAuth e endpoints", () => {
  function client() {
    const fake = new FakeLogisticService({
      baseUrl: BASE,
      clientId: "cid",
      clientSecret: SECRET_A,
      merchantId: STORE_A,
      deliver: async () => new Response(),
    });
    const c = new OdClient(
      {
        restaurantId: STORE_A,
        baseUrl: BASE,
        tokenUrl: "https://freemobi.fake/oauth/token",
        credentials: { clientId: "cid", clientSecret: SECRET_A },
        fetchFn: fake.fetch,
      },
      {},
    );
    return { fake, c };
  }

  it("reaproveita o token e chama cada endpoint no caminho certo", async () => {
    const { fake, c } = client();
    await c.availability({});
    await c.newDelivery({
      orderId: ORDER,
      orderDisplayId: "1",
      merchant: { id: STORE_A, name: "P" },
      customerName: "M",
    });
    await c.readyForPickup(ORDER);
    await c.orderPicked(ORDER);
    await c.finishDelivery(ORDER, { finishDate: "2026-11-06T16:00:00Z" });
    await c.handleProblem(ORDER, { reason: "OTHER", action: "RETURN_TO_STORE" });
    await c.cancel(ORDER, { reason: "OTHER", action: "CANCEL_DELIVERY" });
    await c.details(ORDER);
    expect(fake.calls.filter((x) => x.path === "/oauth/token")).toHaveLength(1);
    const paths = fake.calls
      .filter((x) => x.path !== "/oauth/token")
      .map((x) => `${x.method} ${x.path.replace(ORDER, "{id}")}`);
    expect(paths).toEqual([
      "POST /v1/logistics/availability",
      "POST /v1/logistics/delivery",
      "POST /v1/logistics/readyForPickup/{id}",
      "POST /v1/logistics/orderPicked/{id}",
      "POST /v1/logistics/finishDelivery/{id}",
      "POST /v1/logistics/handleProblem/{id}",
      "POST /v1/logistics/cancel/{id}",
      "GET /v1/logistics/delivery/{id}",
    ]);
  });

  it("credencial errada vira OdError auth; 503 e rede caída viram unavailable", async () => {
    const fake = new FakeLogisticService({
      baseUrl: BASE,
      clientId: "cid",
      clientSecret: SECRET_A,
      merchantId: STORE_A,
      deliver: async () => new Response(),
    });
    const bad = new OdClient(
      {
        restaurantId: STORE_A,
        baseUrl: BASE,
        tokenUrl: "https://freemobi.fake/oauth/token",
        credentials: { clientId: "cid", clientSecret: "errado" },
        fetchFn: fake.fetch,
      },
      {},
    );
    await expect(bad.newDelivery({})).rejects.toMatchObject({ kind: "auth" });
    fake.down = true;
    const c = new OdClient(
      {
        restaurantId: STORE_A,
        baseUrl: BASE,
        tokenUrl: "https://freemobi.fake/oauth/token",
        credentials: { clientId: "cid", clientSecret: SECRET_A },
        fetchFn: fake.fetch,
      },
      {},
    );
    await expect(c.availability({})).rejects.toBeInstanceOf(OdError);
    const dead = new OdClient(
      {
        restaurantId: STORE_A,
        baseUrl: BASE,
        tokenUrl: "https://freemobi.fake/oauth/token",
        credentials: { clientId: "c", clientSecret: "s" },
        fetchFn: (async () => {
          throw new Error("ECONNREFUSED");
        }) as typeof fetch,
      },
      {},
    );
    await expect(dead.cancel(ORDER, {})).rejects.toMatchObject({ kind: "unavailable" });
  });

  it("401 com token vencido renova uma vez e repete", async () => {
    const { fake, c } = client();
    await c.token();
    fake.tokens.clear(); // o servidor esqueceu o token
    await c.details(ORDER).catch(() => undefined);
    expect(fake.calls.filter((x) => x.path === "/oauth/token")).toHaveLength(2);
  });
});
