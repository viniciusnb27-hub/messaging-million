// Prova a edge pedidos-od-ordering: contrato Open Delivery v1.7.1 (Orders) e segurança por loja.
// O fake de banco reproduz a regra das RPCs: a loja vem do token, nunca do pedido pedido.
import { describe, expect, it } from "vitest";
import {
  createOrderingHandler,
  type OrderingDeps,
  type RpcResult,
} from "../../supabase/functions/pedidos-od-ordering/core";
import {
  isPublicIp,
  safeWebhookUrl,
  signBody,
  toOdOrder,
  type OurOrder,
} from "../../supabase/functions/pedidos-od-ordering/od";
import { validateOd } from "./helpers/od-spec";

const FN = "https://eva.example.test/functions/v1/pedidos-od-ordering";
const STORE_A = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa";
const STORE_B = "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb";
const ORDER_A = "cccccccc-cccc-4ccc-8ccc-cccccccccccc";
const ORDER_B = "dddddddd-dddd-4ddd-8ddd-dddddddddddd";
const EVT_A = "eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee";
const SECRET_A = "mpods_secret-a-0000000000000001";
const TOK_A = "tok-A-aaaaaaaaaaaaaaaaaaaa";
const TOK_B = "tok-B-bbbbbbbbbbbbbbbbbbbb";

const ourOrder = (id: string, store: string): OurOrder => ({
  id,
  order_number: "1042",
  status: "new",
  last_status: "new",
  order_type: "delivery",
  created_at: "2026-11-08T15:00:00.000Z",
  estimated_minutes: 40,
  payment_method: "pix",
  payment_status: "paid",
  subtotal_cents: 5000,
  delivery_fee_cents: 890,
  additional_fee_cents: 0,
  discount_cents: 500,
  total_cents: 5390,
  notes: "sem cebola",
  delivery_address: {
    street: "Rua A",
    number: "10",
    neighborhood: "Centro",
    city: "Recife",
    state: "pe",
    postal_code: "50000000",
  },
  merchant: { id: store, name: "Loja" },
  customer: {
    id: "99999999-9999-4999-8999-999999999999",
    name: "Ana",
    phone: "81999999999",
    orders_count: 2,
  },
  items: [
    {
      id: "11111111-1111-4111-8111-111111111111",
      product_id: null,
      name: "Pizza",
      quantity: 2,
      unit_price_cents: 2500,
      total_price_cents: 5000,
      notes: null,
      modifiers: [
        {
          id: "22222222-2222-4222-8222-222222222222",
          option_id: null,
          group_name: "Borda",
          name: "Catupiry",
          price_cents: 0,
        },
      ],
    },
  ],
});

/** Banco simulado: dois tokens (um por loja), um expirado, um revogado. */
function fakeDb() {
  const tokens: Record<string, { store: string; expired?: boolean; revoked?: boolean }> = {
    [TOK_A]: { store: STORE_A },
    [TOK_B]: { store: STORE_B },
    "tok-expired-ccccccccccccc": { store: STORE_A, expired: true },
    "tok-revoked-dddddddddddddd": { store: STORE_A, revoked: true },
  };
  const orders = new Map<string, OurOrder>([
    [ORDER_A, ourOrder(ORDER_A, STORE_A)],
    [ORDER_B, ourOrder(ORDER_B, STORE_B)],
  ]);
  const calls: { fn: string; args: Record<string, unknown> }[] = [];
  const err = (status: number, title: string) => ({ error: { status, title } });
  const auth = (t: unknown): { store: string } | { error: { status: number; title: string } } => {
    const row = typeof t === "string" ? tokens[t] : undefined;
    if (!row || row.expired || row.revoked) return err(401, "Invalid token");
    return { store: row.store };
  };
  const rpc = async (fn: string, args: Record<string, unknown>): Promise<RpcResult> => {
    calls.push({ fn, args });
    const ok = (data: unknown): RpcResult => ({ data, error: null });
    if (fn === "mobipedidos_od_issue_token") {
      return args.p_client_secret === SECRET_A
        ? ok({ data: { access_token: TOK_A, token_type: "bearer", expires_in: 3600 } })
        : ok(err(401, "Invalid client"));
    }
    const a = auth(args.p_token);
    if ("error" in a) return ok(a);
    const o = orders.get(String(args.p_order_id));
    const mine = o && o.merchant.id === a.store;
    if (fn === "mobipedidos_od_get_order")
      return ok(mine ? { data: o } : err(404, "Order not found"));
    if (fn === "mobipedidos_od_order_action")
      return ok(
        mine ? { data: { outcome: "applied", status: "confirmed" } } : err(404, "Order not found"),
      );
    if (fn === "mobipedidos_od_poll_events") {
      return ok({
        data:
          a.store === STORE_A
            ? [
                {
                  eventId: EVT_A,
                  eventType: "CREATED",
                  orderId: ORDER_A,
                  createdAt: "2026-11-08T15:00:00.000Z",
                },
              ]
            : [],
      });
    }
    if (fn === "mobipedidos_od_ack_events") return ok({ data: { acked: 1 } });
    return ok({});
  };
  return { rpc, calls };
}

function setup(over: Partial<OrderingDeps> = {}) {
  const db = fakeDb();
  const deps: OrderingDeps = {
    enabled: true,
    service: () => ({ rpc: db.rpc }),
    fetchFn: (async () => new Response(null, { status: 204 })) as unknown as typeof fetch,
    sweepSecret: "sweep-secret-0000",
    publicBaseUrl: FN,
    tokenLimiter: { check: () => ({ allowed: true, retryAfterSeconds: 0 }) },
    ...over,
  };
  return { handle: createOrderingHandler(deps), db };
}

const get = (path: string, token?: string) =>
  new Request(`${FN}${path}`, { headers: token ? { authorization: `Bearer ${token}` } : {} });
const post = (path: string, body: unknown, token?: string) =>
  new Request(`${FN}${path}`, {
    method: "POST",
    headers: {
      "content-type": "application/json",
      ...(token ? { authorization: `Bearer ${token}` } : {}),
    },
    body: typeof body === "string" ? body : JSON.stringify(body),
  });
const form = (b: string) =>
  new Request(`${FN}/oauth/token`, {
    method: "POST",
    headers: { "content-type": "application/x-www-form-urlencoded" },
    body: b,
  });

describe("pedidos-od-ordering: flag e token", () => {
  it("flag desligada responde 503 em tudo", async () => {
    const { handle } = setup({ enabled: false });
    expect((await handle(get(`/v1/orders/${ORDER_A}`, TOK_A))).status).toBe(503);
  });

  it("emite token e a resposta confere com TokenResponse", async () => {
    const { handle } = setup();
    const res = await handle(
      form(
        `grant_type=client_credentials&client_id=mpod_${"a".repeat(32)}&client_secret=${SECRET_A}`,
      ),
    );
    expect(res.status).toBe(200);
    expect(validateOd("TokenResponse", await res.json())).toEqual([]);
  });

  it("segredo errado, grant errado e corpo incompleto são recusados", async () => {
    const { handle } = setup();
    expect(
      (await handle(form("grant_type=client_credentials&client_id=x&client_secret=errado"))).status,
    ).toBe(401);
    expect((await handle(form("grant_type=password&client_id=x&client_secret=y"))).status).toBe(
      400,
    );
    expect((await handle(form("grant_type=client_credentials"))).status).toBe(400);
  });

  it("rate limit do token devolve 429 com retry-after", async () => {
    const { handle } = setup({
      tokenLimiter: { check: () => ({ allowed: false, retryAfterSeconds: 42 }) },
    });
    const res = await handle(post("/oauth/token", {}));
    expect(res.status).toBe(429);
    expect(res.headers.get("retry-after")).toBe("42");
  });

  it("token expirado, revogado, ausente ou inventado: 401 problem+json", async () => {
    const { handle } = setup();
    for (const t of [
      "tok-expired-ccccccccccccc",
      "tok-revoked-dddddddddddddd",
      "tok-inventado-zzzzzzzzzzzz",
    ]) {
      const res = await handle(get(`/v1/orders/${ORDER_A}`, t));
      expect(res.status).toBe(401);
      expect(res.headers.get("content-type")).toContain("application/problem+json");
      expect(validateOd("Error", await res.json())).toEqual([]);
    }
    expect((await handle(get(`/v1/orders/${ORDER_A}`))).status).toBe(401);
    expect((await handle(get("/v1/events:polling", "tok-expired-ccccccccccccc"))).status).toBe(401);
  });
});

describe("pedidos-od-ordering: isolamento por loja", () => {
  it("loja A lê o pedido A e o Order confere com a spec", async () => {
    const { handle } = setup();
    const res = await handle(get(`/v1/orders/${ORDER_A}`, TOK_A));
    expect(res.status).toBe(200);
    const body = await res.json();
    expect(validateOd("Order", body)).toEqual([]);
    expect(body.type).toBe("DELIVERY");
    expect(body.total.orderAmount.value).toBe(53.9);
  });

  it("loja B pedindo pedido da loja A recebe 404 igual a inexistente", async () => {
    const { handle } = setup();
    const cross = await handle(get(`/v1/orders/${ORDER_A}`, TOK_B));
    const missing = await handle(get("/v1/orders/ffffffff-ffff-4fff-8fff-ffffffffffff", TOK_B));
    expect(cross.status).toBe(404);
    expect(await cross.json()).toEqual(await missing.json());
  });

  it("loja B não muda status do pedido da loja A", async () => {
    const { handle } = setup();
    const res = await handle(
      post(
        `/v1/orders/${ORDER_A}/confirm`,
        { createdAt: "2026-11-08T15:00:00Z", orderExternalCode: "1" },
        TOK_B,
      ),
    );
    expect(res.status).toBe(404);
  });

  it("a edge nunca manda loja ao banco: só token e pedido", async () => {
    const { handle, db } = setup();
    await handle(get(`/v1/orders/${ORDER_A}?merchantId=${STORE_B}`, TOK_A));
    await handle(get("/v1/events:polling", TOK_A));
    for (const c of db.calls) {
      expect(Object.keys(c.args).some((k) => /restaurant|merchant|store/i.test(k))).toBe(false);
    }
  });

  it("polling devolve só eventos da loja do token, com orderURL", async () => {
    const { handle } = setup();
    const a = await handle(get("/v1/events:polling", TOK_A));
    expect(a.status).toBe(200);
    const events = await a.json();
    expect(events[0].orderURL).toBe(`${FN}/v1/orders/${ORDER_A}`);
    for (const e of events) expect(validateOd("Event", e)).toEqual([]);
    expect((await handle(get("/v1/events:polling", TOK_B))).status).toBe(204);
  });
});

describe("pedidos-od-ordering: eventos e ações", () => {
  it("eventType inválido é 400; ack aceita até 100 ids uuid", async () => {
    const { handle } = setup();
    expect((await handle(get("/v1/events:polling?eventType=NOPE", TOK_A))).status).toBe(400);
    expect((await handle(post("/v1/events/acknowledgment", [{ id: "x" }], TOK_A))).status).toBe(
      400,
    );
    expect((await handle(post("/v1/events/acknowledgment", [{ id: EVT_A }], TOK_A))).status).toBe(
      202,
    );
    const many = Array.from({ length: 101 }, () => ({ id: EVT_A }));
    expect((await handle(post("/v1/events/acknowledgment", many, TOK_A))).status).toBe(400);
  });

  it("ações do PDV devolvem 202; cancelamento exige o corpo da spec", async () => {
    const { handle } = setup();
    for (const a of ["confirm", "preparing", "readyForPickup", "dispatch", "delivered"]) {
      expect((await handle(post(`/v1/orders/${ORDER_A}/${a}`, {}, TOK_A))).status).toBe(202);
    }
    const bad = post(`/v1/orders/${ORDER_A}/requestCancellation`, { code: "OUTDATED_MENU" }, TOK_A);
    expect((await handle(bad)).status).toBe(400);
    const good = post(
      `/v1/orders/${ORDER_A}/requestCancellation`,
      { reason: "x", code: "OUTDATED_MENU", mode: "MANUAL" },
      TOK_A,
    );
    expect((await handle(good)).status).toBe(202);
    expect((await handle(post(`/v1/orders/${ORDER_A}/inventada`, {}, TOK_A))).status).toBe(404);
  });

  it("corpo grande ou JSON ruim é 400", async () => {
    const { handle } = setup();
    expect((await handle(post(`/v1/orders/${ORDER_A}/confirm`, "{ruim", TOK_A))).status).toBe(400);
    expect(
      (await handle(post(`/v1/orders/${ORDER_A}/confirm`, "x".repeat(70_000), TOK_A))).status,
    ).toBe(400);
  });
});

describe("pedidos-od-ordering: Order e dados pessoais", () => {
  it("mapeia pickup e indoor conforme a spec", () => {
    for (const type of ["pickup", "dine_in"] as const) {
      const o = {
        ...ourOrder(ORDER_A, STORE_A),
        order_type: type,
        delivery_address: null,
        payment_status: "pending",
      };
      const od = toOdOrder(o);
      expect(validateOd("Order", od)).toEqual([]);
      expect(od.delivery).toBeUndefined();
    }
  });

  it("não vaza campo fora do que o pedido exige", () => {
    const text = JSON.stringify(toOdOrder(ourOrder(ORDER_A, STORE_A)));
    expect(text).not.toMatch(/tenant|tracking_token|email|cpf|document/i);
  });
});

describe("pedidos-od-ordering: webhook de saída assinado", () => {
  const claim = {
    credential_id: "12121212-1212-4212-8212-121212121212",
    restaurant_id: STORE_A,
    webhook_url: "https://pdv.example.com/hooks/od",
    app_id: "33333333-3333-4333-8333-333333333333",
    event: {
      eventId: EVT_A,
      eventType: "CREATED",
      orderId: ORDER_A,
      createdAt: "2026-11-08T15:00:00.000Z",
    },
  };

  function sweepSetup(url = claim.webhook_url, fetchStatus = 204, addresses = ["93.184.216.34"]) {
    const finished: Record<string, unknown>[] = [];
    const sent: {
      redirect?: string;
      url: string;
      headers: Record<string, string>;
      body: string;
    }[] = [];
    const base = setup({
      resolveHost: async () => addresses,
      service: () => ({
        rpc: async (fn, args) => {
          if (fn === "mobipedidos_od_webhook_claim")
            return { data: [{ ...claim, webhook_url: url }], error: null };
          if (fn === "mobipedidos_od_webhook_secret") return { data: SECRET_A, error: null };
          if (fn === "mobipedidos_od_webhook_finish") finished.push(args);
          return { data: {}, error: null };
        },
      }),
      fetchFn: (async (u: string, init: RequestInit) => {
        sent.push({
          redirect: init.redirect,
          url: u,
          headers: init.headers as Record<string, string>,
          body: String(init.body),
        });
        return new Response(null, { status: fetchStatus });
      }) as unknown as typeof fetch,
    });
    return { ...base, finished, sent };
  }
  const sweepReq = (secret?: string) =>
    new Request(`${FN}/webhook-sweep`, {
      method: "POST",
      headers: secret ? { "x-sweep-secret": secret } : {},
    });

  it("sem segredo do worker, 403", async () => {
    const { handle, sent } = sweepSetup();
    expect((await handle(sweepReq())).status).toBe(403);
    expect((await handle(sweepReq("errado-errado-000"))).status).toBe(403);
    expect(sent.length).toBe(0);
  });

  it("envia Event conforme a spec com X-App-Signature = HMAC SHA256 do corpo", async () => {
    const { handle, sent, finished } = sweepSetup();
    expect((await handle(sweepReq("sweep-secret-0000"))).status).toBe(200);
    expect(sent).toHaveLength(1);
    const h = sent[0].headers;
    expect(h["X-App-Signature"]).toBe(await signBody(SECRET_A, sent[0].body));
    expect(h["X-App-MerchantId"]).toBe(STORE_A);
    expect(h["X-App-Id"]).toBe(claim.app_id);
    expect(validateOd("Event", JSON.parse(sent[0].body))).toEqual([]);
    expect(finished[0]).toMatchObject({ p_ok: true, p_http_status: 204 });
  });

  it("assinatura muda se o corpo muda ou o segredo é outro", async () => {
    const a = await signBody(SECRET_A, "{}");
    expect(await signBody(SECRET_A, "{ }")).not.toBe(a);
    expect(await signBody("outro-segredo-0000000000", "{}")).not.toBe(a);
  });

  it("URL insegura não é chamada (SSRF) e a tentativa falha", async () => {
    for (const bad of [
      "http://pdv.example.com/x",
      "https://127.0.0.1/x",
      "https://localhost/x",
      "https://10.0.0.1/x",
      "https://u:p@pdv.example.com/x",
    ]) {
      expect(safeWebhookUrl(bad)).toBeNull();
    }
    const { handle, sent, finished } = sweepSetup("http://169.254.169.254/latest");
    await handle(sweepReq("sweep-secret-0000"));
    expect(sent).toHaveLength(0);
    expect(finished[0]).toMatchObject({ p_ok: false });
  });

  it("resposta não-2xx do parceiro marca falha para nova tentativa", async () => {
    const { handle, finished } = sweepSetup(claim.webhook_url, 500);
    await handle(sweepReq("sweep-secret-0000"));
    expect(finished[0]).toMatchObject({ p_ok: false, p_http_status: 500 });
  });

  it("DNS que resolve para endereço interno ou de metadata não é chamado (SSRF)", async () => {
    for (const addr of [
      ["169.254.169.254"],
      ["10.0.0.5"],
      ["127.0.0.1"],
      ["93.184.216.34", "192.168.1.10"],
      ["::1"],
      ["fd00::1"],
      ["fe80::1"],
      ["::ffff:169.254.169.254"],
    ]) {
      const { handle, sent, finished } = sweepSetup(claim.webhook_url, 204, addr);
      await handle(sweepReq("sweep-secret-0000"));
      expect(sent).toHaveLength(0);
      expect(finished[0]).toMatchObject({ p_ok: false });
    }
  });

  it("sem resolvedor ou sem endereço, nada sai (falha fechada)", async () => {
    const { handle, sent } = sweepSetup(claim.webhook_url, 204, []);
    await handle(sweepReq("sweep-secret-0000"));
    expect(sent).toHaveLength(0);
  });

  it("não segue redirect e trata 3xx como falha", async () => {
    const { handle, sent, finished } = sweepSetup(claim.webhook_url, 302);
    await handle(sweepReq("sweep-secret-0000"));
    expect(sent[0].redirect).toBe("manual");
    expect(finished[0]).toMatchObject({ p_ok: false, p_http_status: 302 });
  });

  it("isPublicIp: faixas privadas, loopback, link-local e embutidas", () => {
    for (const ip of [
      "0.0.0.0",
      "10.1.2.3",
      "100.64.0.1",
      "127.0.0.1",
      "169.254.169.254",
      "172.16.0.1",
      "172.31.255.255",
      "192.168.0.1",
      "198.18.0.1",
      "224.0.0.1",
      "255.255.255.255",
      "::",
      "::1",
      "fc00::1",
      "fd12::1",
      "fe80::1",
      "ff02::1",
      "2001:db8::1",
      "::ffff:10.0.0.1",
      "::ffff:a9fe:a9fe",
      "64:ff9b::a9fe:a9fe",
      "2002:a9fe:a9fe::1",
      "lixo",
    ])
      expect(isPublicIp(ip), ip).toBe(false);
    for (const ip of [
      "93.184.216.34",
      "8.8.8.8",
      "172.32.0.1",
      "2606:4700:4700::1111",
      "::ffff:8.8.8.8",
    ])
      expect(isPublicIp(ip), ip).toBe(true);
  });
});
