import { describe, expect, it } from "vitest";
import {
  createLogisticsHandler,
  createMemoryLimiter,
  type LogisticsDeps,
  type RpcClient,
  type RpcResult,
} from "../../supabase/functions/pedidos-logistics/core";
import { FakeFoodyService } from "../../supabase/functions/pedidos-logistics/fake";
import { OdClient, signBody } from "../../supabase/functions/pedidos-logistics/od";
import {
  foody,
  freemobi,
  isProviderId,
  providerFor,
} from "../../supabase/functions/pedidos-logistics/providers";

const FOODY = "https://foody.fake/v1";
const FREEMOBI = "https://freemobi.fake/v1";
const FN = "https://eva.example.test/functions/v1/pedidos-logistics";
const STORE = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa";
const OTHER = "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb";
const ORDER = "cccccccc-cccc-4ccc-8ccc-cccccccccccc";
const DISPATCH = "dddddddd-dddd-4ddd-8ddd-dddddddddddd";
const CLIENT_SECRET = "foody-client-secret-0001";
const HOOK_TOKEN = "0123456789abcdef0123456789abcdef";

type Handler = (args: Record<string, unknown>) => RpcResult | Promise<RpcResult>;
const ok = (data: unknown): RpcResult => ({ data, error: null });
const err = (message: string): RpcResult => ({ data: null, error: { message } });

const profile = {
  provider: "foody",
  pickup_address: {
    street: "Rua A",
    number: "10",
    district: "Centro",
    city: "Recife",
    state: "pe",
    postal_code: "50000000",
  },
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
};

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

function build(handlers: Record<string, Handler> = {}, over: Partial<LogisticsDeps> = {}) {
  const service = rpcDouble({
    od_service_restaurant_for_webhook: (a) =>
      a.p_merchant_id === STORE
        ? ok({
            found: true,
            restaurant_id: STORE,
            provider: "foody",
            client_secret: CLIENT_SECRET,
            webhook_token: HOOK_TOKEN,
          })
        : a.p_merchant_id === OTHER
          ? ok({
              found: true,
              restaurant_id: OTHER,
              provider: "freemobi",
              client_secret: "freemobi-secret-0002",
              webhook_token: null,
            })
          : ok({ found: false }),
    od_service_apply_event: () => ok({ duplicate: false, applied: true }),
    od_service_get_credentials: () =>
      ok({ provider: "foody", client_id: "cid", client_secret: CLIENT_SECRET }),
    ...handlers,
  });
  const user = rpcDouble({});
  const ref: { handle?: (req: Request) => Promise<Response> } = {};
  const fake = new FakeFoodyService({
    baseUrl: FOODY,
    clientId: "cid",
    clientSecret: CLIENT_SECRET,
    merchantId: STORE,
    restaurantId: STORE,
    hookToken: HOOK_TOKEN,
    deliver: (path, headers, body) =>
      ref.handle!(new Request(`${FN}${path}`, { method: "POST", headers, body })),
  });
  const deps: LogisticsDeps = {
    enabled: true,
    service: () => service.client,
    user: () => user.client,
    fetchFn: fake.fetch,
    baseUrl: FREEMOBI, // Freemobi sem fake aqui: se a Foody usasse esta URL o teste falharia
    foody: { baseUrl: FOODY },
    allowedOrigins: [],
    sweepSecret: "sweep-secret",
    quoteLimiter: createMemoryLimiter(100, 60_000),
    quoteSlugLimiter: createMemoryLimiter(100, 60_000),
    ...over,
  };
  const handle = createLogisticsHandler(deps);
  ref.handle = handle;
  return { handle, service, user, fake };
}

const post = (path: string, body: unknown) =>
  new Request(`${FN}${path}`, {
    method: "POST",
    headers: { "content-type": "application/json" },
    body: JSON.stringify(body),
  });

describe("camada de provedor", () => {
  it("resolve o provedor e cai em Freemobi quando desconhecido", () => {
    expect(isProviderId("foody")).toBe(true);
    expect(isProviderId("ifood")).toBe(false);
    expect(providerFor("foody")).toBe(foody);
    expect(providerFor("freemobi")).toBe(freemobi);
    expect(providerFor(undefined)).toBe(freemobi);
    expect(providerFor("x")).toBe(freemobi);
  });

  it("Foody lê a taxa de orderDeliveryFee; Freemobi segue em deliveryPrice.price", () => {
    expect(
      foody.parseAvailability({
        orderDeliveryFee: { value: 12.5, currency: "BRL" },
        ETAs: { deliveryEtaInMinutes: 40 },
      }),
    ).toMatchObject({ feeCents: 1250, etaMinutes: 40 });
    expect(
      freemobi.parseAvailability({ deliveryPrice: { price: { value: 8.9, currency: "BRL" } } }),
    ).toMatchObject({ feeCents: 890 });
    expect(foody.parseAvailability({ vehicles: { availableVehicles: 0 } })).toBeNull();
  });
});

describe("cliente OAuth Foody", () => {
  it("expires_in em epoch vira no máximo 6 h e o token é reaproveitado", async () => {
    const t = build();
    let clock = 1_000_000;
    const client = new OdClient({
      baseUrl: FOODY,
      tokenUrl: "https://foody.fake/oauth/token",
      credentials: { clientId: "cid", clientSecret: CLIENT_SECRET },
      fetchFn: t.fake.fetch,
      maxTokenTtlSeconds: foody.maxTokenTtlSeconds,
      availabilityAuth: true,
      now: () => clock,
    });
    const a = await client.token();
    clock += 5 * 3600 * 1000; // dentro das 6 h
    expect(await client.token()).toBe(a);
    clock += 2 * 3600 * 1000; // passou das 6 h: renova (sem o teto, o epoch faria durar para sempre)
    expect(await client.token()).not.toBe(a);
  });
});

describe("cotação (Foody)", () => {
  const ctx = ok({
    enabled: true,
    restaurant_id: STORE,
    restaurant_name: "Pizzaria",
    provider: "foody",
    fallback_mode: "zone",
    quote_ttl_seconds: 300,
    has_credentials: true,
    profile,
  });

  it("usa a URL da Foody, manda Bearer e guarda o frete de orderDeliveryFee", async () => {
    const t = build({
      od_service_quote_context: () => ctx,
      od_service_store_quote: (a) =>
        ok({ delivery_quote_id: "q-1", fee_cents: a.p_fee_cents, eta_minutes: a.p_eta_minutes }),
    });
    const res = await t.handle(post("/quote", { slug: "pizzaria", subtotal_cents: 4000, address }));
    expect(res.status).toBe(200);
    expect(await res.json()).toMatchObject({ mode: "quote", fee_cents: 890, eta_minutes: 40 });
    const call = t.fake.calls.find((c) => c.path.endsWith("/logistics/availability"))!;
    expect(call.authorization).toMatch(/^Bearer fake-token-/);
    expect(t.fake.calls.every((c) => !c.path.includes("freemobi"))).toBe(true);
  });

  it("Foody fora do ar: plano B pela zona, sem guardar cotação", async () => {
    const t = build({ od_service_quote_context: () => ctx });
    t.fake.down = true;
    const res = await t.handle(post("/quote", { slug: "pizzaria", subtotal_cents: 4000, address }));
    expect(await res.json()).toMatchObject({ mode: "zone", reason: "unavailable" });
    expect(t.service.count("od_service_store_quote")).toBe(0);
  });

  it("URL da Foody ausente no ambiente: plano B, nunca cai na URL da Freemobi", async () => {
    const t = build({ od_service_quote_context: () => ctx }, { foody: { baseUrl: null } });
    const res = await t.handle(post("/quote", { slug: "pizzaria", subtotal_cents: 4000, address }));
    expect(await res.json()).toMatchObject({ mode: "zone", reason: "not_configured" });
    expect(t.fake.calls).toHaveLength(0);
  });
});

describe("envio e cancelamento (Foody)", () => {
  const attempt = {
    skip: false,
    dispatch_id: DISPATCH,
    attempt_no: 1,
    restaurant_id: STORE,
    order: {
      id: ORDER,
      number: "1042",
      created_at: "2026-11-06T15:00:00Z",
      total_cents: 5890,
      delivery_fee_cents: 890,
      payment_method: "pix",
      payment_status: "paid",
      customer_name: "Maria",
      notes: null,
      delivery_address: address,
    },
    phone: "11987654321",
    items: [{ name: "Pizza", quantity: 2 }],
    merchant: { id: STORE, name: "Pizzaria" },
    profile,
  };
  const userReq = (path: string, body: unknown, method = "POST") =>
    new Request(`${FN}${path}`, {
      method,
      headers: { "content-type": "application/json", authorization: "Bearer user.jwt.token" },
      body: JSON.stringify(body),
    });

  it("sweep envia o pedido à Foody e registra o deliveryId", async () => {
    const t = build({
      od_service_pending_attempts: () => ok([{ dispatch_id: DISPATCH, kind: "send" }]),
      od_service_prepare_attempt: () => ok(attempt),
      od_service_record_sent: () => ok({ state: "pending" }),
    });
    const res = await t.handle(
      new Request(`${FN}/sweep`, { method: "POST", headers: { "x-sweep-secret": "sweep-secret" } }),
    );
    expect(res.status).toBe(200);
    const sent = t.fake.lastDeliveryBody()!;
    expect(sent.orderId).toBe(ORDER);
    expect(sent.payments).toEqual({ method: "ONLINE" });
    expect(t.service.calls.find((c) => c.fn === "od_service_record_sent")!.args).toMatchObject({
      p_event: "PENDING",
    });
  });

  it("rejeição síncrona (422) vira request_failed", async () => {
    const t = build({
      od_service_pending_attempts: () => ok([{ dispatch_id: DISPATCH, kind: "send" }]),
      od_service_prepare_attempt: () => ok(attempt),
    });
    t.fake.rejectNextDelivery = 422;
    await t.handle(
      new Request(`${FN}/sweep`, { method: "POST", headers: { "x-sweep-secret": "sweep-secret" } }),
    );
    expect(t.service.calls.find((c) => c.fn === "od_service_record_failure")!.args).toMatchObject({
      p_error_code: "REJECTED_422",
    });
  });

  it("cancelamento chama /logistics/cancel na Foody e grava o resultado", async () => {
    const t = build({
      od_service_pending_attempts: () => ok([{ dispatch_id: DISPATCH, kind: "send" }]),
      od_service_prepare_attempt: () => ok(attempt),
      od_service_record_sent: () => ok({ state: "pending" }),
      od_service_get_dispatch: () =>
        ok({ restaurant_id: STORE, order_id: ORDER, state: "cancel_requested" }),
    });
    await t.handle(
      new Request(`${FN}/sweep`, { method: "POST", headers: { "x-sweep-secret": "sweep-secret" } }),
    );
    t.user.client.rpc = (async () =>
      ok({ dispatch_id: DISPATCH, state: "cancel_requested" })) as RpcClient["rpc"];
    const res = await t.handle(userReq("/cancel", { order_id: ORDER, reason: "OTHER" }));
    expect(await res.json()).toMatchObject({ state: "cancel_requested", error: null });
    expect(t.fake.calls.some((c) => c.path.endsWith(`/logistics/cancel/${ORDER}`))).toBe(true);
    expect(t.service.calls.find((c) => c.fn === "od_service_record_cancel")!.args).toMatchObject({
      p_ok: true,
    });
  });
});

describe("webhook da Foody", () => {
  it("token certo na URL aplica o evento (sem assinatura) e leva ao banco o id da loja", async () => {
    const t = build();
    await t.fake.fetch("https://foody.fake/oauth/token", {
      method: "POST",
      headers: { "content-type": "application/x-www-form-urlencoded" },
      body: new URLSearchParams({
        grant_type: "client_credentials",
        client_id: "cid",
        client_secret: CLIENT_SECRET,
      }).toString(),
    });
    // O fake só conhece pedidos enviados; registra um para montar os eventos.
    const tok = [...t.fake.tokens][0];
    await t.fake.fetch(`${FOODY}/logistics/delivery`, {
      method: "POST",
      headers: { authorization: `Bearer ${tok}`, "content-type": "application/json" },
      body: JSON.stringify({ orderId: ORDER, orderDisplayId: "1042", merchant: { id: STORE } }),
    });
    for (const type of ["ACCEPTED", "ORDER_PICKED", "ORDER_DELIVERED"] as const) {
      const res = await t.fake.sendHook(ORDER, type);
      expect(res.status).toBe(200);
    }
    const applied = t.service.calls.filter((c) => c.fn === "od_service_apply_event");
    expect(applied.map((c) => (c.args.p_event as { event: { type: string } }).event.type)).toEqual([
      "ACCEPTED",
      "ORDER_PICKED",
      "ORDER_DELIVERED",
    ]);
    expect(applied[0].args.p_restaurant_id).toBe(STORE);
    expect(t.service.calls.find((c) => c.fn === "od_service_restaurant_for_webhook")!.args).toEqual(
      { p_merchant_id: STORE },
    );
  });

  it("token errado, ausente ou de outra loja: 403 e nada aplicado", async () => {
    const t = build();
    expect((await t.fake.hookRaw("{}", "errado-errado-errado-errado")).status).toBe(403);
    expect((await t.fake.hookRaw("{}", "")).status).toBe(403);
    const none = await t.handle(
      new Request(`${FN}/deliveryUpdate/${STORE}`, { method: "POST", body: "{}" }),
    );
    expect(none.status).toBe(403);
    const unknown = await t.handle(
      new Request(
        `${FN}/deliveryUpdate/${"eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee"}?token=${HOOK_TOKEN}`,
        {
          method: "POST",
          body: "{}",
        },
      ),
    );
    expect(unknown.status).toBe(403);
    expect(t.service.count("od_service_apply_event")).toBe(0);
  });

  it("loja Freemobi não aceita token na URL (só assinatura)", async () => {
    const t = build();
    const res = await t.handle(
      new Request(`${FN}/deliveryUpdate/${OTHER}?token=${HOOK_TOKEN}`, {
        method: "POST",
        body: "{}",
      }),
    );
    expect(res.status).toBe(403);
  });

  it("assinatura HMAC válida com o client secret também autentica a Foody", async () => {
    const t = build();
    const raw = JSON.stringify({
      deliveryId: "x",
      orderId: ORDER,
      event: { type: "ACCEPTED", datetime: "2026-11-07T10:00:00Z" },
    });
    const res = await t.handle(
      new Request(`${FN}/deliveryUpdate`, {
        method: "POST",
        headers: {
          "x-app-merchantid": STORE,
          "x-app-signature": await signBody(CLIENT_SECRET, raw),
        },
        body: raw,
      }),
    );
    expect(res.status).toBe(200);
    expect(t.service.count("od_service_apply_event")).toBe(1);
  });

  it("payload de teste do gatilho e evento desconhecido respondem 200 e são ignorados", async () => {
    const t = build();
    const test = await t.fake.sendHookTest();
    expect(test.status).toBe(200);
    expect(await test.json()).toMatchObject({ ignored: "not_a_delivery_event" });
    const junk = await t.fake.hookRaw("não é json");
    expect(junk.status).toBe(200);
    expect(t.service.count("od_service_apply_event")).toBe(0);
  });

  it("pedido que não é nosso (404 do banco) responde 200; falha do banco responde 503 para a Foody repetir", async () => {
    const raw = JSON.stringify({
      deliveryId: "x",
      orderId: ORDER,
      event: { type: "ACCEPTED", datetime: "2026-11-07T10:00:00Z" },
    });
    const notOurs = build({
      od_service_apply_event: () => err("MP-DELIVERY-404-NOT_FOUND"),
    });
    expect((await notOurs.fake.hookRaw(raw)).status).toBe(200);
    const down = build({ od_service_apply_event: () => err("boom") });
    expect((await down.fake.hookRaw(raw)).status).toBe(503);
  });
});

describe("credenciais da Foody", () => {
  const put = (body: unknown) =>
    new Request(`${FN}/credentials`, {
      method: "PUT",
      headers: { "content-type": "application/json", authorization: "Bearer user.jwt.token" },
      body: JSON.stringify(body),
    });

  it("grava no cofre pelo canal da Foody, devolve só o token do gatilho e nunca o segredo", async () => {
    const t = build({
      od_service_put_provider_credentials: (a) =>
        ok({ has_credentials: true, webhook_token: a.p_webhook_token }),
    });
    t.user.client.rpc = (async () => ok({ authorized: true })) as RpcClient["rpc"];
    const res = await t.handle(
      put({
        restaurant_id: STORE,
        provider: "foody",
        client_id: "cid-foody",
        client_secret: "segredo-do-painel-foody",
      }),
    );
    const text = await res.text();
    expect(res.status).toBe(200);
    expect(text).not.toContain("segredo-do-painel-foody");
    const body = JSON.parse(text);
    expect(body).toMatchObject({ has_credentials: true, provider: "foody" });
    expect(body.webhook_token).toMatch(/^[0-9a-f]{48}$/);
    expect(
      t.service.calls.find((c) => c.fn === "od_service_put_provider_credentials")!.args,
    ).toMatchObject({ p_provider: "foody", p_client_id: "cid-foody" });
  });

  it("provedor inválido é 400 e não grava", async () => {
    const t = build();
    t.user.client.rpc = (async () => ok({ authorized: true })) as RpcClient["rpc"];
    const res = await t.handle(
      put({ restaurant_id: STORE, provider: "ifood", client_id: "cid", client_secret: "12345678" }),
    );
    expect(res.status).toBe(400);
    expect(t.service.calls).toHaveLength(0);
  });
});
