import { describe, expect, it, vi } from "vitest";
import {
  createCardapioHandler,
  type CardapioDeps,
  type IntrospectResult,
  type LogisticsCall,
} from "../../supabase/functions/yatta-api-cardapio/core";

const BASE = "https://eva.example.test/functions/v1/yatta-api-cardapio/cardapio";
const TOKEN = `yat_at_${"a".repeat(64)}`;
const CLIENT = "11111111-1111-4111-8111-111111111111";
const EMPRESA = "33333333-3333-4333-8333-333333333333";
const STORE = "44444444-4444-4444-8444-444444444444";
const ORDER = "55555555-5555-4555-8555-555555555555";
const ITEM = "66666666-6666-4666-8666-666666666666";
const KEY = "chave-idempotencia-0001";
const ALL_SCOPES = [
  "cardapio.stores.read",
  "cardapio.stores.write",
  "cardapio.orders.read",
  "cardapio.orders.write",
  "cardapio.delivery.write",
];

type Rpc = (name: string, args: Record<string, unknown>) => Promise<unknown>;

function setup(overrides: Partial<CardapioDeps> = {}, rpc?: Rpc) {
  const rpcMock = vi.fn(rpc ?? (async () => ({ ok: true, data: {} })));
  const logistics = vi.fn(
    async (_call: LogisticsCall) => new Response(JSON.stringify({}), { status: 200 }),
  );
  const introspect = vi.fn(
    async (): Promise<IntrospectResult> => ({
      active: true,
      api_client_id: CLIENT,
      empresa_id: EMPRESA,
      environment: "production",
      scopes: ALL_SCOPES,
    }),
  );
  const deps: CardapioDeps = {
    enabled: true,
    environment: "production",
    introspect,
    rpc: rpcMock,
    logistics,
    allow: () => true,
    now: () => new Date("2026-11-08T12:00:00Z"),
    log: () => {},
    ...overrides,
  };
  return { handler: createCardapioHandler(deps), rpc: rpcMock, logistics, introspect };
}

function req(method: string, path: string, body?: unknown, headers: Record<string, string> = {}) {
  return new Request(`${BASE}${path}`, {
    method,
    headers: {
      authorization: `Bearer ${TOKEN}`,
      "content-type": "application/json",
      ...headers,
    },
    body: body === undefined ? undefined : JSON.stringify(body),
  });
}

const ORDER_INPUT = {
  externalOrderId: "ext-1",
  channel: "app-parceiro",
  menuVersionId: "77777777-7777-4777-8777-777777777777",
  orderType: "pickup",
  paymentMethod: "pix",
  consumer: { name: "Maria", phone: "(11) 99999-0000" },
  items: [{ productId: ITEM, quantity: 2 }],
};

describe("yatta-api-cardapio: acesso", () => {
  it("responde 503 com a flag desligada, sem tocar no banco", async () => {
    const { handler, introspect } = setup({ enabled: false });
    const res = await handler(req("GET", "/stores"));
    expect(res.status).toBe(503);
    expect(introspect).not.toHaveBeenCalled();
  });

  it("recusa token ausente, malformado e inativo com 401", async () => {
    const { handler } = setup({ introspect: async () => ({ active: false }) });
    expect((await handler(req("GET", "/stores", undefined, { authorization: "" }))).status).toBe(
      401,
    );
    expect(
      (await handler(req("GET", "/stores", undefined, { authorization: "Bearer x" }))).status,
    ).toBe(401);
    expect((await handler(req("GET", "/stores"))).status).toBe(401);
  });

  it("recusa escopo insuficiente e ambiente trocado com 403", async () => {
    const readOnly = setup({
      introspect: async () => ({
        active: true,
        api_client_id: CLIENT,
        empresa_id: EMPRESA,
        environment: "production",
        scopes: ["cardapio.stores.read"],
      }),
    });
    expect(
      (
        await readOnly.handler(
          req("POST", `/stores/${STORE}/orders`, ORDER_INPUT, { "idempotency-key": KEY }),
        )
      ).status,
    ).toBe(403);
    const sandbox = setup({ environment: "sandbox" });
    expect((await sandbox.handler(req("GET", "/stores"))).status).toBe(403);
  });

  it("passa o recorte do token ao banco e nunca o que vem na requisição", async () => {
    const { handler, rpc } = setup(undefined, async () => ({
      data: [],
      page: { hasMore: false, nextCursor: null },
    }));
    const res = await handler(
      req("GET", "/stores?limit=10", undefined, { "x-empresa-id": "outra" }),
    );
    expect(res.status).toBe(200);
    expect(rpc).toHaveBeenCalledWith("eva_api_cd_stores_list", {
      p_api_client_id: CLIENT,
      p_empresa_id: EMPRESA,
      p_limit: 10,
      p_cursor: null,
    });
  });

  it("loja de outro parceiro some como 404 e não vaza o motivo", async () => {
    const { handler } = setup(undefined, async () => ({ error: "store_not_found" }));
    const res = await handler(req("GET", `/stores/${STORE}`));
    expect(res.status).toBe(404);
    expect((await res.json()).code).toBe("CD-STORE-404-NOT-FOUND");
  });

  it("aplica limite de taxa e rota inexistente", async () => {
    expect((await setup({ allow: () => false }).handler(req("GET", "/stores"))).status).toBe(429);
    expect((await setup().handler(req("GET", "/nada"))).status).toBe(404);
    expect((await setup().handler(req("DELETE", "/stores"))).status).toBe(405);
  });
});

describe("yatta-api-cardapio: cardápio", () => {
  const front = {
    published_at: "2026-11-07T10:00:00Z",
    menu: {
      menu_version_id: "77777777-7777-4777-8777-777777777777",
      etag: "abcdef0123456789abcdef",
      categories: [
        {
          id: "c1",
          name: "Pizzas",
          sort_order: 1,
          products: [
            {
              id: ITEM,
              name: "Margherita",
              price_cents: 4200,
              available: true,
              modifier_groups: [
                {
                  id: "g1",
                  name: "Borda",
                  min_selections: 0,
                  max_selections: 1,
                  options: [{ id: "o1", name: "Catupiry", price_adjustment_cents: 500 }],
                },
              ],
            },
          ],
        },
      ],
    },
    store: {
      open_now: true,
      accepting_orders: true,
      avg_preparation_minutes: 30,
      payment_methods: ["pix"],
    },
    delivery_zones: [{ id: "z1", max_minutes: 40 }],
    unavailable_item_ids: [ITEM],
  };

  it("monta o menu com preço em centavos, item indisponível e ETag", async () => {
    const { handler } = setup(undefined, async () => ({ ok: true, data: front }));
    const res = await handler(req("GET", `/stores/${STORE}/menu`));
    expect(res.status).toBe(200);
    expect(res.headers.get("etag")).toBe('"abcdef0123456789abcdef"');
    const menu = await res.json();
    expect(menu.products[0]).toMatchObject({ price: 4200, available: false, categoryId: "c1" });
    expect(menu.modifierGroups[0].options[0].price).toBe(500);
    expect(menu.publishedAt).toBe("2026-11-07T10:00:00Z");
  });

  it("devolve 304 quando o ETag confere", async () => {
    const { handler } = setup(undefined, async () => ({ ok: true, data: front }));
    const res = await handler(
      req("GET", `/stores/${STORE}/menu`, undefined, {
        "if-none-match": '"abcdef0123456789abcdef"',
      }),
    );
    expect(res.status).toBe(304);
  });

  it("mostra o estado da loja agora", async () => {
    const { handler } = setup(undefined, async () => ({ ok: true, data: front }));
    const runtime = await (await handler(req("GET", `/stores/${STORE}/runtime`))).json();
    expect(runtime).toMatchObject({
      open: true,
      orderTypes: ["pickup", "delivery"],
      estimatedMinutes: { pickup: 30, delivery: 70 },
      unavailableItemIds: [ITEM],
    });
  });

  it("alterar disponibilidade exige Idempotency-Key e boolean", async () => {
    const { handler, rpc } = setup(undefined, async () => ({
      ok: true,
      data: { itemId: ITEM, available: false, updatedAt: "x" },
    }));
    const path = `/stores/${STORE}/items/${ITEM}/availability`;
    expect((await handler(req("PATCH", path, { available: false }))).status).toBe(400);
    expect(
      (await handler(req("PATCH", path, { available: "no" }, { "idempotency-key": KEY }))).status,
    ).toBe(400);
    expect(
      (await handler(req("PATCH", path, { available: false }, { "idempotency-key": KEY }))).status,
    ).toBe(200);
    expect(rpc).toHaveBeenCalledTimes(1);
  });
});

describe("yatta-api-cardapio: pedidos", () => {
  it("manda ao banco só a lista fechada e ignora preço, total e taxa do corpo", async () => {
    const { handler, rpc } = setup(undefined, async () => ({
      ok: true,
      data: { orderId: ORDER, idempotentReplay: false, trackingToken: "t".repeat(43) },
    }));
    const res = await handler(
      req(
        "POST",
        `/stores/${STORE}/orders`,
        {
          ...ORDER_INPUT,
          total: 1,
          deliveryFee: 0,
          discount: 9999,
          items: [{ productId: ITEM, quantity: 1, price: 1, unit_price_cents: 1 }],
        },
        { "idempotency-key": KEY },
      ),
    );
    expect(res.status).toBe(201);
    const args = rpc.mock.calls[0][1] as Record<string, unknown>;
    const payload = args.p_payload as Record<string, unknown>;
    expect(Object.keys(payload).sort()).toEqual(
      ["consumer", "items", "menu_version_id", "order_type", "payment_method"].sort(),
    );
    expect(JSON.stringify(payload)).not.toMatch(/discount|unit_price|price|total|fee/);
    expect(args).toMatchObject({
      p_channel: "app-parceiro",
      p_external_order_id: "ext-1",
      p_store_id: STORE,
    });
  });

  it("corpo grande demais responde 413 sem chegar ao banco", async () => {
    const { handler, rpc } = setup();
    const res = await handler(
      req(
        "POST",
        `/stores/${STORE}/orders`,
        { ...ORDER_INPUT, notes: "x".repeat(70_000) },
        { "idempotency-key": KEY },
      ),
    );
    expect(res.status).toBe(413);
    expect(rpc).not.toHaveBeenCalled();
  });

  it("repetir externalOrderId + canal devolve 200 com idempotentReplay", async () => {
    const { handler } = setup(undefined, async () => ({
      ok: true,
      data: { orderId: ORDER, idempotentReplay: true },
    }));
    const res = await handler(
      req("POST", `/stores/${STORE}/orders`, ORDER_INPUT, { "idempotency-key": KEY }),
    );
    expect(res.status).toBe(200);
    expect((await res.json()).idempotentReplay).toBe(true);
  });

  it("valida entrada antes de chamar o banco", async () => {
    const { handler, rpc } = setup();
    const bad = {
      ...ORDER_INPUT,
      orderType: "delivery",
      paymentMethod: "bitcoin",
      consumer: { name: "", phone: "abc" },
      items: [{ productId: "nao-uuid", quantity: 0 }],
    };
    const res = await handler(
      req("POST", `/stores/${STORE}/orders`, bad, { "idempotency-key": KEY }),
    );
    expect(res.status).toBe(400);
    const fields = (await res.json()).errors.map((e: { field: string }) => e.field);
    expect(fields).toEqual(
      expect.arrayContaining(["paymentMethod", "consumer.name", "consumer.phone", "delivery"]),
    );
    expect(rpc).not.toHaveBeenCalled();
  });

  it("traduz recusa do MobiPedidos pelo status do código", async () => {
    const { handler } = setup(undefined, async () => ({
      error: "mp",
      mp: "MP-ORDER-422-MIN_ORDER",
    }));
    const res = await handler(
      req("POST", `/stores/${STORE}/orders`, ORDER_INPUT, { "idempotency-key": KEY }),
    );
    expect(res.status).toBe(422);
    expect((await res.json()).code).toBe("CD-MP-ORDER-422-MIN_ORDER");
  });

  it("movimenta pedido e responde 409 quando versão ou status não batem", async () => {
    const input = { command: "confirm", expectedStatus: "new", expectedVersion: 1 };
    const ok = setup(undefined, async () => ({
      ok: true,
      data: { id: ORDER, status: "confirmed" },
    }));
    expect(
      (
        await ok.handler(
          req("POST", `/orders/${ORDER}/transitions`, input, { "idempotency-key": KEY }),
        )
      ).status,
    ).toBe(200);
    const conflict = setup(undefined, async () => ({ error: "version_conflict" }));
    expect(
      (
        await conflict.handler(
          req("POST", `/orders/${ORDER}/transitions`, input, { "idempotency-key": KEY }),
        )
      ).status,
    ).toBe(409);
    expect(
      (
        await ok.handler(
          req(
            "POST",
            `/orders/${ORDER}/transitions`,
            { ...input, command: "explode" },
            { "idempotency-key": KEY },
          ),
        )
      ).status,
    ).toBe(400);
  });

  it("lista eventos por cursor numérico", async () => {
    const { handler, rpc } = setup(undefined, async () => ({
      ok: true,
      data: { data: [], page: { hasMore: false, nextCursor: null } },
    }));
    expect((await handler(req("GET", `/stores/${STORE}/order-events?cursor=abc`))).status).toBe(
      400,
    );
    expect((await handler(req("GET", `/stores/${STORE}/order-events?cursor=42`))).status).toBe(200);
    expect(rpc).toHaveBeenCalledTimes(1);
  });
});

describe("yatta-api-cardapio: logística", () => {
  const status = {
    ok: true,
    data: { orderId: ORDER, event: "PENDING", updatedAt: "2026-11-08T12:00:00Z" },
  };

  it("cotação passa o slug da loja e traduz o resultado do operador", async () => {
    const { handler, logistics } = setup(undefined, async () => ({
      ok: true,
      data: { slug: "loja-um" },
    }));
    logistics.mockResolvedValueOnce(
      new Response(
        JSON.stringify({
          mode: "quote",
          delivery_quote_id: "q1",
          fee_cents: 890,
          eta_minutes: 35,
          expires_at: "e",
        }),
        { status: 200 },
      ),
    );
    const address = {
      postalCode: "01310-100",
      street: "Av X",
      number: "10",
      neighborhood: "Centro",
      city: "SP",
      state: "sp",
    };
    const res = await handler(
      req("POST", `/stores/${STORE}/delivery/quote`, { address, orderTotal: 5000 }),
    );
    expect(res.status).toBe(200);
    expect(await res.json()).toEqual({
      mode: "operator",
      deliveryQuoteId: "q1",
      fee: 890,
      estimatedMinutes: 35,
      expiresAt: "e",
    });
    const sent = logistics.mock.calls[0][0];
    expect(sent.path).toBe("/quote");
    expect(JSON.parse(sent.body ?? "{}")).toMatchObject({ slug: "loja-um", subtotal_cents: 5000 });
  });

  it("cotação sem preço cai na taxa por zona", async () => {
    const { handler, logistics } = setup(undefined, async () => ({
      ok: true,
      data: { slug: "loja-um" },
    }));
    logistics.mockResolvedValueOnce(
      new Response(JSON.stringify({ mode: "disabled" }), { status: 200 }),
    );
    const address = {
      postalCode: "01310100",
      street: "Av X",
      number: "10",
      neighborhood: "Centro",
      city: "SP",
      state: "SP",
    };
    const res = await handler(req("POST", `/stores/${STORE}/delivery/quote`, { address }));
    expect((await res.json()).mode).toBe("zone");
  });

  it("despacho encaminha com o recorte do token e responde 202", async () => {
    const { handler, logistics } = setup(undefined, async () => status);
    const res = await handler(
      req("POST", `/orders/${ORDER}/delivery/dispatch`, undefined, { "idempotency-key": KEY }),
    );
    expect(res.status).toBe(202);
    const sent = logistics.mock.calls[0][0];
    expect(sent.path).toBe("/dispatch");
    expect(sent.scope).toEqual({ apiClientId: CLIENT, empresaId: EMPRESA });
    expect(JSON.parse(sent.body ?? "{}")).toEqual({ order_id: ORDER, idempotency_key: KEY });
  });

  it("recusa do operador vira problem com o status do código", async () => {
    const { handler, logistics } = setup(undefined, async () => status);
    logistics.mockResolvedValueOnce(
      new Response(JSON.stringify({ code: "MP-DELIVERY-409-ACTIVE_ATTEMPT" }), { status: 409 }),
    );
    const res = await handler(
      req("POST", `/orders/${ORDER}/delivery/dispatch`, undefined, { "idempotency-key": KEY }),
    );
    expect(res.status).toBe(409);
    expect((await res.json()).code).toBe("CD-MP-DELIVERY-409-ACTIVE_ATTEMPT");
  });

  it("operador fora do ar vira 502 sem detalhe", async () => {
    const { handler, logistics } = setup(undefined, async () => status);
    logistics.mockResolvedValueOnce(
      new Response(JSON.stringify({ code: "MP-DELIVERY-502-UPSTREAM" }), { status: 502 }),
    );
    const res = await handler(
      req("POST", `/orders/${ORDER}/delivery/ready`, undefined, { "idempotency-key": KEY }),
    );
    expect(res.status).toBe(502);
  });

  it("problema na entrega exige código e usa ação padrão", async () => {
    const { handler, logistics } = setup(undefined, async () => status);
    const path = `/orders/${ORDER}/delivery/problem`;
    expect((await handler(req("POST", path, {}, { "idempotency-key": KEY }))).status).toBe(400);
    const ok = await handler(
      req(
        "POST",
        path,
        { code: "CUSTOMER_ABSENT", description: "ninguém" },
        { "idempotency-key": KEY },
      ),
    );
    expect(ok.status).toBe(202);
    expect(JSON.parse(logistics.mock.calls[0][0].body ?? "{}")).toMatchObject({
      reason: "CUSTOMER_ABSENT",
      action: "RETURN_TO_STORE",
      message: "ninguém",
    });
  });

  it("credenciais vão ao cofre e nunca voltam na resposta", async () => {
    const { handler, logistics } = setup(undefined, async (name) =>
      name === "eva_api_cd_logistics_set" || name === "eva_api_cd_logistics_get"
        ? {
            ok: true,
            data: {
              operatorId: "freemobi",
              enabled: true,
              autoDispatchStatus: null,
              credentialsStored: true,
            },
          }
        : { ok: true, data: {} },
    );
    const res = await handler(
      req(
        "PUT",
        `/stores/${STORE}/logistics`,
        {
          operatorId: "freemobi",
          enabled: true,
          clientId: "cli-123",
          clientSecret: "segredo-super-secreto",
        },
        { "idempotency-key": KEY },
      ),
    );
    expect(res.status).toBe(200);
    expect(JSON.stringify(await res.json())).not.toMatch(/segredo|cli-123/);
    expect(logistics.mock.calls[0][0].path).toBe("/credentials");
    expect(JSON.parse(logistics.mock.calls[0][0].body ?? "{}").restaurant_id).toBe(STORE);
  });

  it("operador fora do catálogo é recusado e só clientId sozinho também", async () => {
    const { handler, rpc } = setup();
    const path = `/stores/${STORE}/logistics`;
    expect(
      (
        await handler(
          req("PUT", path, { operatorId: "outro", enabled: true }, { "idempotency-key": KEY }),
        )
      ).status,
    ).toBe(400);
    expect(
      (
        await handler(
          req(
            "PUT",
            path,
            { operatorId: "freemobi", enabled: true, clientId: "abc" },
            { "idempotency-key": KEY },
          ),
        )
      ).status,
    ).toBe(400);
    expect(rpc).not.toHaveBeenCalled();
  });

  it("lista o catálogo de operadores", async () => {
    const res = await setup().handler(req("GET", "/logistics/operators"));
    expect((await res.json()).data[0].id).toBe("freemobi");
  });
});

describe("yatta-api-cardapio: recebimento do operador", () => {
  const hook = (path: string, body: string, headers: Record<string, string> = {}) =>
    new Request(`${BASE}${path}`, {
      method: "POST",
      headers: {
        "x-app-merchantid": STORE,
        "x-app-signature": "ab".repeat(32),
        "content-type": "application/json",
        ...headers,
      },
      body,
    });

  it("deliveryUpdate repassa o corpo bruto e os cabeçalhos sem exigir OAuth", async () => {
    const { handler, logistics, introspect } = setup();
    const raw = '{"orderId":"x","event":{"type":"ORDER_PICKED"}}';
    const res = await handler(hook("/logistics/deliveryUpdate", raw));
    expect(res.status).toBe(200);
    expect(introspect).not.toHaveBeenCalled();
    const sent = logistics.mock.calls[0][0];
    expect(sent.path).toBe("/deliveryUpdate");
    expect(sent.body).toBe(raw);
    expect(sent.headers?.["x-app-merchantid"]).toBe(STORE);
    expect(sent.scope).toBeUndefined();
  });

  it("confirmationCode usa o caminho próprio e assinatura inválida vira 401", async () => {
    const { handler, logistics } = setup();
    logistics.mockResolvedValueOnce(
      new Response(JSON.stringify({ code: "MP-DELIVERY-403-SIGNATURE" }), { status: 403 }),
    );
    const res = await handler(
      hook("/logistics/confirmationCode", '{"orderId":"x","deliveryCode":"1"}'),
    );
    expect(res.status).toBe(401);
    expect(logistics.mock.calls[0][0].path).toBe("/logistics/confirmationCode");
  });

  it("código errado volta 400 com o título do operador", async () => {
    const { handler, logistics } = setup();
    logistics.mockResolvedValueOnce(
      new Response(JSON.stringify({ title: "Código não confere" }), { status: 400 }),
    );
    const res = await handler(hook("/logistics/confirmationCode", "{}"));
    expect(res.status).toBe(400);
    expect((await res.json()).title).toBe("Código não confere");
  });

  it("sem cabeçalho de loja não passa pelo limitador nem chega à logística", async () => {
    const { handler, logistics } = setup({
      allow: (k) => !k.startsWith("webhook:") || k !== "webhook:",
    });
    const res = await handler(hook("/logistics/deliveryUpdate", "{}", { "x-app-merchantid": "" }));
    expect(res.status).toBe(429);
    expect(logistics).not.toHaveBeenCalled();
  });

  it("flag desligada também barra o recebimento", async () => {
    const { handler, logistics } = setup({ enabled: false });
    expect((await handler(hook("/logistics/deliveryUpdate", "{}"))).status).toBe(503);
    expect(logistics).not.toHaveBeenCalled();
  });
});
