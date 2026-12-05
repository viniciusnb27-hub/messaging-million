import {
  clientIp,
  createMemoryRateLimiter,
  createSharedRateLimiter,
  createOrderCoreHandler,
  parseOrigins,
  etagMatches,
  statusForCode,
  STOREFRONT_CACHE_CONTROL,
  type OrderCoreDeps,
  type RpcResult,
} from "./core.ts";

function assertEquals<T>(actual: T, expected: T): void {
  if (JSON.stringify(actual) !== JSON.stringify(expected)) {
    throw new Error(`expected ${JSON.stringify(expected)}, received ${JSON.stringify(actual)}`);
  }
}

const BASE = "https://eva.example.test/functions/v1/pedidos-order-core";
const TOKEN = "a".repeat(43);

function deps(result: RpcResult, overrides: Partial<OrderCoreDeps> = {}) {
  const calls: Array<{ fn: string; args: Record<string, unknown> }> = [];
  const open = () => ({ allowed: true, retryAfterSeconds: 0 });
  const value: OrderCoreDeps = {
    enabled: true,
    client: () => ({
      rpc: async (fn, args) => {
        calls.push({ fn, args });
        return result;
      },
    }),
    allowedOrigins: ["https://pedidos.example.test"],
    checkoutLimiter: open,
    readLimiter: open,
    ...overrides,
  };
  return { value, calls };
}

const checkout = (body: unknown) =>
  new Request(`${BASE}/checkout`, {
    method: "POST",
    headers: { "content-type": "application/json", origin: "https://pedidos.example.test" },
    body: JSON.stringify(body),
  });

Deno.test("stays off until the flag is on", async () => {
  const { value, calls } = deps({ data: {}, error: null }, { enabled: false });
  const response = await createOrderCoreHandler(value)(new Request(`${BASE}/storefront?slug=loja`));
  assertEquals(response.status, 503);
  assertEquals((await response.json()).code, "MP-ORDER-503-DISABLED");
  assertEquals(calls.length, 0);
});

Deno.test("checkout calls only mobipedidos_create_order with slug, key and payload", async () => {
  const { value, calls } = deps({ data: { order_id: "o1", order_number: "0001" }, error: null });
  const response = await createOrderCoreHandler(value)(
    checkout({ slug: "loja-demo", idempotency_key: "k".repeat(20), payload: { items: [] } }),
  );
  assertEquals(response.status, 201);
  assertEquals(response.headers.get("Access-Control-Allow-Origin"), "https://pedidos.example.test");
  assertEquals(calls, [
    {
      fn: "mobipedidos_create_order",
      args: { p_slug: "loja-demo", p_idempotency_key: "k".repeat(20), p_payload: { items: [] } },
    },
  ]);
});

Deno.test("checkout refuses tenant ids and unknown keys", async () => {
  const { value, calls } = deps({ data: {}, error: null });
  const response = await createOrderCoreHandler(value)(
    checkout({ slug: "loja", idempotency_key: "k".repeat(20), payload: {}, tenant_id: "x" }),
  );
  assertEquals(response.status, 400);
  assertEquals(calls.length, 0);
});

Deno.test("storefront and tracking are GET-only reads through their RPCs", async () => {
  const { value, calls } = deps({ data: { restaurant: {} }, error: null });
  const handler = createOrderCoreHandler(value);
  assertEquals((await handler(new Request(`${BASE}/storefront?slug=loja-demo`))).status, 200);
  assertEquals((await handler(new Request(`${BASE}/track?token=${TOKEN}`))).status, 200);
  assertEquals((await handler(new Request(`${BASE}/track?token=short`))).status, 404);
  assertEquals((await handler(new Request(`${BASE}/storefront?slug=Bad Slug`))).status, 404);
  assertEquals(
    (await handler(new Request(`${BASE}/storefront?slug=loja`, { method: "POST" }))).status,
    405,
  );
  assertEquals(calls, [
    { fn: "mobipedidos_public_storefront", args: { p_slug: "loja-demo" } },
    { fn: "mobipedidos_track_order", args: { p_tracking_token: TOKEN } },
  ]);
});

Deno.test("maps MP codes and hides raw database errors", async () => {
  const known = deps({ data: null, error: { message: "MP-STORE-404-NOT_FOUND" } });
  const response = await createOrderCoreHandler(known.value)(
    new Request(`${BASE}/storefront?slug=loja`),
  );
  assertEquals(response.status, 404);
  const raw = deps({
    data: null,
    error: { message: 'relation "x" does not exist', code: "42P01" },
  });
  const hidden = await createOrderCoreHandler(raw.value)(
    new Request(`${BASE}/storefront?slug=loja`),
  );
  assertEquals(hidden.status, 500);
  assertEquals((await hidden.json()).code, "MP-ORDER-500-INTERNAL");
});

Deno.test("rate limits per route and never grants a wildcard origin", async () => {
  const limiter = createMemoryRateLimiter(1, 60_000);
  assertEquals(limiter("k", 0).allowed, true);
  assertEquals(limiter("k", 1).allowed, false);
  assertEquals(parseOrigins("https://a.test, *, ,https://b.test"), [
    "https://a.test",
    "https://b.test",
  ]);
  assertEquals(statusForCode("MP-ORDER-429-RATE_LIMIT"), 429);
  assertEquals(statusForCode("weird"), 500);
});

Deno.test("unknown routes are 404", async () => {
  const { value } = deps({ data: {}, error: null });
  assertEquals((await createOrderCoreHandler(value)(new Request(`${BASE}/admin`))).status, 404);
});

Deno.test("rate limit key ignores client-supplied forwarding headers", () => {
  const spoofed = new Request(BASE, {
    headers: { "x-forwarded-for": "1.2.3.4", "x-real-ip": "5.6.7.8" },
  });
  assertEquals(clientIp(spoofed), "unknown");
  const edge = new Request(BASE, {
    headers: { "cf-connecting-ip": "9.9.9.9", "x-forwarded-for": "1.2.3.4" },
  });
  assertEquals(clientIp(edge), "9.9.9.9");
});

Deno.test("Pix stays out of the storefront while its flag is off", async () => {
  const { value, calls } = deps({ data: {}, error: null });
  const handler = createOrderCoreHandler(value);
  const options = await handler(new Request(`${BASE}/payment-options?slug=loja`));
  assertEquals(await options.json(), { online_pix: false });
  const pix = await handler(
    new Request(`${BASE}/pix`, {
      method: "POST",
      body: JSON.stringify({ token: TOKEN, document: "52998224725" }),
    }),
  );
  assertEquals((await pix.json()).code, "MP-PAY-503-DISABLED");
  assertEquals(calls.length, 0);
});

Deno.test("flag off keeps /pix-status open for charges already dispatched", async () => {
  const { value, calls } = deps({ data: { order_status: "awaiting_payment" }, error: null });
  const status = await createOrderCoreHandler(value)(
    new Request(`${BASE}/pix-status?token=${TOKEN}`),
  );
  assertEquals(status.status, 200);
  assertEquals(calls[0].fn, "mobipedidos_pix_status");
});

Deno.test("flag off refuses an online checkout before the database", async () => {
  const { value, calls } = deps({ data: {}, error: null });
  const response = await createOrderCoreHandler(value)(
    new Request(`${BASE}/checkout`, {
      method: "POST",
      body: JSON.stringify({
        slug: "loja",
        idempotency_key: "k".repeat(20),
        payload: { payment_method: "online" },
      }),
    }),
  );
  assertEquals((await response.json()).code, "MP-PAY-503-DISABLED");
  assertEquals(calls.length, 0);
});

Deno.test("POST /pix refuses a bad CPF before touching the database", async () => {
  const { value, calls } = deps({ data: {}, error: null }, { pixEnabled: true });
  const response = await createOrderCoreHandler(value)(
    new Request(`${BASE}/pix`, {
      method: "POST",
      body: JSON.stringify({ token: TOKEN, document: "11111111111" }),
    }),
  );
  assertEquals((await response.json()).code, "MP-PAY-400-DOCUMENT");
  assertEquals(response.status, 400);
  assertEquals(calls.length, 0);
});

Deno.test("POST /pix never accepts extra fields such as an amount", async () => {
  const { value } = deps({ data: {}, error: null }, { pixEnabled: true });
  const response = await createOrderCoreHandler(value)(
    new Request(`${BASE}/pix`, {
      method: "POST",
      body: JSON.stringify({ token: TOKEN, document: "52998224725", amount_cents: 1 }),
    }),
  );
  assertEquals((await response.json()).code, "MP-ORDER-400-PAYLOAD");
});

Deno.test("rate limit compartilhado usa a RPC e cai para a memória se ela falhar", async () => {
  const calls: Array<Record<string, unknown>> = [];
  const make =
    (result: { data: unknown; error: { message?: string; code?: string } | null }) => () => ({
      rpc: (_fn: string, args: Record<string, unknown>) => {
        calls.push(args);
        return Promise.resolve(result);
      },
    });
  const fallback = createMemoryRateLimiter(1, 60_000);

  const denied = createSharedRateLimiter(
    make({ data: { allowed: false, hits: 21, retry_after_seconds: 17 }, error: null }),
    20,
    60_000,
    fallback,
  );
  assertEquals(await denied("checkout:1.1.1.1", 0), { allowed: false, retryAfterSeconds: 17 });
  assertEquals(calls[0], { p_key: "checkout:1.1.1.1", p_limit: 20, p_window_seconds: 60 });

  const allowed = createSharedRateLimiter(
    make({ data: { allowed: true, hits: 1, retry_after_seconds: 0 }, error: null }),
    20,
    60_000,
    fallback,
  );
  assertEquals(await allowed("k", 0), { allowed: true, retryAfterSeconds: 0 });

  // RPC com erro: usa a memória (1 por janela) e registra a falha, sem derrubar o pedido.
  const events: Array<Record<string, unknown>> = [];
  const broken = createSharedRateLimiter(
    make({ data: null, error: { code: "42P01" } }),
    20,
    60_000,
    fallback,
    (event) => events.push(event),
  );
  assertEquals((await broken("z", 0)).allowed, true);
  assertEquals((await broken("z", 1)).allowed, false);
  assertEquals(events[0].event, "rate_limit_shared_failed");

  // Sem cliente configurado: também cai para a memória.
  const noClient = createSharedRateLimiter(
    () => null,
    20,
    60_000,
    createMemoryRateLimiter(1, 60_000),
  );
  assertEquals((await noClient("y", 0)).allowed, true);
  assertEquals((await noClient("y", 1)).allowed, false);
});

const STORE = {
  restaurant: { slug: "loja", name: "Loja", whatsapp_phone: "5511999999999" },
  store: { open_now: true },
  menu: { etag: "m1", categories: [{ id: "c1", items: [{ id: "i1", price_cents: 1000 }] }] },
};
const storefront = (headers: Record<string, string> = {}, slug = "loja") =>
  new Request(`${BASE}/storefront?slug=${slug}`, {
    headers: { origin: "https://pedidos.example.test", ...headers },
  });

Deno.test("vitrine sai com cache público curto, ETag forte e Vary por origem", async () => {
  const { value } = deps({ data: STORE, error: null });
  const response = await createOrderCoreHandler(value)(storefront());
  assertEquals(response.status, 200);
  assertEquals(response.headers.get("Cache-Control"), STOREFRONT_CACHE_CONTROL);
  assertEquals(STOREFRONT_CACHE_CONTROL, "public, max-age=30, stale-while-revalidate=60");
  assertEquals(/^"[A-Za-z0-9_-]{43}"$/.test(response.headers.get("ETag") ?? ""), true);
  assertEquals(response.headers.get("Vary"), "Origin");
  assertEquals(response.headers.get("Content-Type"), "application/json; charset=utf-8");
  assertEquals(await response.json(), STORE);
});

Deno.test("vitrine responde 304 sem corpo quando If-None-Match bate", async () => {
  const { value } = deps({ data: STORE, error: null });
  const handler = createOrderCoreHandler(value);
  const etag = (await handler(storefront())).headers.get("ETag") ?? "";
  for (const header of [etag, `W/${etag}`, `"outro", ${etag}`, "*"]) {
    const response = await handler(storefront({ "If-None-Match": header }));
    assertEquals(response.status, 304);
    assertEquals(await response.text(), "");
    assertEquals(response.headers.get("ETag"), etag);
    assertEquals(response.headers.get("Cache-Control"), STOREFRONT_CACHE_CONTROL);
    assertEquals(
      response.headers.get("Access-Control-Allow-Origin"),
      "https://pedidos.example.test",
    );
  }
  const miss = await handler(storefront({ "If-None-Match": '"outro"' }));
  assertEquals(miss.status, 200);
});

Deno.test("ETag da vitrine muda quando o conteúdo muda (preço, horário, loja)", async () => {
  const etagFor = async (data: unknown, slug = "loja") => {
    const { value } = deps({ data, error: null });
    return (await createOrderCoreHandler(value)(storefront({}, slug))).headers.get("ETag");
  };
  const base = await etagFor(STORE);
  assertEquals(await etagFor(structuredClone(STORE)), base);
  const pricier = structuredClone(STORE);
  pricier.menu.categories[0].items[0].price_cents = 1100;
  const closed = structuredClone(STORE);
  closed.store.open_now = false;
  const other = { ...structuredClone(STORE), restaurant: { ...STORE.restaurant, slug: "outra" } };
  const etags = new Set([
    base,
    await etagFor(pricier),
    await etagFor(closed),
    await etagFor(other),
  ]);
  assertEquals(etags.size, 4);
});

Deno.test("só a vitrine com 200 é cacheável: erros e demais rotas seguem no-store", async () => {
  const notFound = deps({ data: null, error: { message: "MP-STORE-404-NOT_FOUND" } });
  const missing = await createOrderCoreHandler(notFound.value)(storefront());
  assertEquals(missing.status, 404);
  assertEquals(missing.headers.get("Cache-Control"), "no-store");
  assertEquals(missing.headers.get("ETag"), null);

  const limited = deps(
    { data: STORE, error: null },
    { readLimiter: () => ({ allowed: false, retryAfterSeconds: 5 }) },
  );
  const tooMany = await createOrderCoreHandler(limited.value)(storefront());
  assertEquals(tooMany.status, 429);
  assertEquals(tooMany.headers.get("Cache-Control"), "no-store");

  const { value } = deps({
    data: { order_id: "o1", status: "new", online_pix: false },
    error: null,
  });
  const handler = createOrderCoreHandler(value);
  const reads = [
    new Request(`${BASE}/track?token=${TOKEN}`),
    new Request(`${BASE}/pix-status?token=${TOKEN}`),
    new Request(`${BASE}/payment-options?slug=loja`),
    checkout({ slug: "loja", idempotency_key: "k".repeat(20), payload: { items: [] } }),
  ];
  for (const request of reads) {
    request.headers.set("If-None-Match", "*");
    const response = await handler(request);
    assertEquals(response.status === 200 || response.status === 201, true);
    assertEquals(response.headers.get("Cache-Control"), "no-store");
    assertEquals(response.headers.get("ETag"), null);
  }
});

Deno.test("If-None-Match: lista, curinga e prefixo fraco", () => {
  assertEquals(etagMatches(null, '"a"'), false);
  assertEquals(etagMatches('"b"', '"a"'), false);
  assertEquals(etagMatches('"b", W/"a"', '"a"'), true);
  assertEquals(etagMatches("*", '"a"'), true);
});
