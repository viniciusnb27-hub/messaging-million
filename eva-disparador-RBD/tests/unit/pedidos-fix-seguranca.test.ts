import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";
import { type ChannelAdapter } from "../../supabase/functions/pedidos-channels/ports";
import {
  type RpcClient as ChannelRpc,
  runTick,
} from "../../supabase/functions/pedidos-channels/core";
import {
  createClientErrorHandler,
  scrubPii,
} from "../../supabase/functions/pedidos-client-error/core";
import {
  createLogisticsHandler,
  createMemoryLimiter,
  type LogisticsDeps,
  type RpcResult,
  sameSecret,
} from "../../supabase/functions/pedidos-logistics/core";
import { FakeLogisticService } from "../../supabase/functions/pedidos-logistics/fake";
import { OdClient, toOdAddress } from "../../supabase/functions/pedidos-logistics/od";
import {
  clientIp,
  createMemoryRateLimiter,
  createOrderCoreHandler,
} from "../../supabase/functions/pedidos-order-core/core";

const BASE = "https://freemobi.fake/v1";
const FN = "https://eva.example.test/functions/v1/pedidos-logistics";
const TOKEN_URL = "https://freemobi.fake/oauth/token";
const STORE_A = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa";
const STORE_B = "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb";
const SECRET = "k".repeat(18);
const OTHER_SECRET = "j".repeat(18);

const ok = (data: unknown): RpcResult => ({ data, error: null });
const err = (message: string): RpcResult => ({ data: null, error: { message } });

const address = {
  postal_code: "50030-000",
  street: "Rua B",
  number: "99",
  neighborhood: "Boa Vista",
  city: "Recife",
  state: "PE",
  complement: "ap 2",
  latitude: -8.05,
  longitude: -34.9,
};

const profile = {
  pickup_address: {
    street: "Rua A",
    number: "10",
    district: "Centro",
    city: "Recife",
    state: "pe",
    postal_code: "50000000",
    latitude: -8.06,
    longitude: -34.87,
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

type Handler = (args: Record<string, unknown>) => RpcResult;

function build(over: Partial<LogisticsDeps> = {}, handlers: Record<string, Handler> = {}) {
  const calls: Array<{ fn: string; args: Record<string, unknown> }> = [];
  const service = {
    rpc: async (fn: string, args: Record<string, unknown>) => {
      calls.push({ fn, args });
      const handler = {
        od_service_get_credentials: () => ok({ client_id: "cid", client_secret: SECRET }),
        od_service_quote_context: () =>
          ok({
            enabled: true,
            restaurant_id: STORE_A,
            restaurant_name: "Pizzaria",
            fallback_mode: "zone",
            quote_ttl_seconds: 300,
            has_credentials: true,
            profile,
          }),
        od_service_store_quote: () =>
          ok({
            delivery_quote_id: "q-1",
            fee_cents: 890,
            eta_minutes: 35,
            expires_at: "2026-11-06T15:05:00Z",
          }),
        ...handlers,
      }[fn];
      return handler ? handler(args) : ok(null);
    },
  };
  const user = { rpc: async () => ok({}) };
  const fake = new FakeLogisticService({
    baseUrl: BASE,
    clientId: "cid",
    clientSecret: SECRET,
    merchantId: STORE_A,
    deliver: async () => new Response(),
  });
  const handle = createLogisticsHandler({
    enabled: true,
    service: () => service,
    user: () => user,
    fetchFn: fake.fetch,
    baseUrl: BASE,
    allowedOrigins: [],
    sweepSecret: SECRET,
    quoteLimiter: createMemoryLimiter(100, 60_000),
    quoteSlugLimiter: createMemoryLimiter(100, 60_000),
    ...over,
  });
  return { handle, calls, fake };
}

const quote = (headers: Record<string, string> = {}, slug = "pizzaria") =>
  new Request(`${FN}/quote`, {
    method: "POST",
    headers,
    body: JSON.stringify({ slug, subtotal_cents: 4000, address }),
  });
const sweep = () =>
  new Request(`${FN}/sweep`, { method: "POST", headers: { "x-sweep-secret": SECRET } });

describe("achado 2: cache do token OAuth", () => {
  function tokenServer(acceptedSecret: string) {
    const issued: string[] = [];
    const fetchFn = (async (_input: unknown, init?: RequestInit) => {
      const secret = new URLSearchParams(String(init?.body)).get("client_secret");
      if (secret !== acceptedSecret) return new Response("{}", { status: 401 });
      issued.push(String(secret));
      return new Response(
        JSON.stringify({ access_token: `token-${issued.length}`, expires_in: 3600 }),
      );
    }) as typeof fetch;
    return { issued, fetchFn };
  }
  const client = (scope: object, fetchFn: typeof fetch, restaurantId: string, secret: string) =>
    new OdClient(
      {
        restaurantId,
        baseUrl: BASE,
        tokenUrl: TOKEN_URL,
        credentials: { clientId: "cid", clientSecret: secret },
        fetchFn,
      },
      scope,
    );

  it("loja com o client_id de outra e segredo errado não herda o token", async () => {
    const scope = {};
    const { fetchFn } = tokenServer(SECRET);
    expect(await client(scope, fetchFn, STORE_A, SECRET).token()).toBe("token-1");
    await expect(client(scope, fetchFn, STORE_B, OTHER_SECRET).token()).rejects.toMatchObject({
      kind: "auth",
    });
  });

  it("mesma loja com segredo trocado não reaproveita o token antigo", async () => {
    const scope = {};
    const { fetchFn } = tokenServer(SECRET);
    await client(scope, fetchFn, STORE_A, SECRET).token();
    await expect(client(scope, fetchFn, STORE_A, OTHER_SECRET).token()).rejects.toMatchObject({
      kind: "auth",
    });
  });

  it("mesma credencial na mesma loja segue usando o cache", async () => {
    const scope = {};
    const { fetchFn, issued } = tokenServer(SECRET);
    await client(scope, fetchFn, STORE_A, SECRET).token();
    await client(scope, fetchFn, STORE_A, SECRET).token();
    expect(issued).toHaveLength(1);
  });

  it("client_id de outra loja responde 409, sem vazar detalhe", async () => {
    const { handle } = build(
      { user: () => ({ rpc: async () => ok({}) }) },
      { od_service_put_credentials: () => err("MP-DELIVERY-409-CLIENT_ID_TAKEN") },
    );
    const res = await handle(
      new Request(`${FN}/credentials`, {
        method: "PUT",
        headers: { authorization: "Bearer x" },
        body: JSON.stringify({ restaurant_id: STORE_A, client_id: "cid", client_secret: SECRET }),
      }),
    );
    expect(res.status).toBe(409);
    expect(await res.json()).toEqual({ code: "MP-DELIVERY-409-CLIENT_ID_TAKEN" });
  });
});

describe("achado 3: rate limit de /quote", () => {
  it("x-forwarded-for do cliente não abre balde novo", async () => {
    const { handle } = build({ quoteLimiter: createMemoryLimiter(1, 60_000) });
    const edge = { "cf-connecting-ip": "9.9.9.9" };
    expect((await handle(quote({ ...edge, "x-forwarded-for": "1.1.1.1" }))).status).toBe(200);
    const blocked = await handle(quote({ ...edge, "x-forwarded-for": "2.2.2.2" }));
    expect(blocked.status).toBe(429);
    expect(blocked.headers.get("retry-after")).not.toBeNull();
  });

  it("muitos IPs na mesma loja param no limite por slug, sem chamar a Freemobi", async () => {
    const { handle, fake } = build({ quoteSlugLimiter: createMemoryLimiter(1, 60_000) });
    expect((await handle(quote({ "cf-connecting-ip": "1.1.1.1" }))).status).toBe(200);
    const before = fake.calls.length;
    expect((await handle(quote({ "cf-connecting-ip": "2.2.2.2" }))).status).toBe(429);
    expect(fake.calls.length).toBe(before);
    expect((await handle(quote({ "cf-connecting-ip": "3.3.3.3" }, "outra-loja"))).status).toBe(200);
  });

  it("o Map tem teto: chave nova derruba só a mais antiga", () => {
    const limiter = createMemoryLimiter(1, 60_000, () => 0, 2);
    limiter.check("a");
    limiter.check("b");
    expect(limiter.check("b").allowed).toBe(false);
    limiter.check("c");
    expect(limiter.check("a").allowed).toBe(true);
    expect(limiter.check("c").allowed).toBe(false);
  });
});

describe("achado 4: frete fraudado", () => {
  it("coordenada e complemento do cliente não vão à cotação", async () => {
    const { handle, calls, fake } = build();
    expect((await handle(quote())).status).toBe(200);
    const sent = fake.calls.find((c) => c.path.endsWith("/logistics/availability"))?.body as {
      deliveryAddress: Record<string, unknown>;
      pickupAddress: Record<string, unknown>;
    };
    expect(sent.deliveryAddress).not.toHaveProperty("latitude");
    expect(sent.deliveryAddress).not.toHaveProperty("longitude");
    expect(sent.deliveryAddress.complement).toBe("");
    expect(sent.pickupAddress.latitude).toBe(-8.06);
    expect(calls.find((c) => c.fn === "od_service_store_quote")?.args.p_address).toEqual({
      postal_code: "50030-000",
      street: "Rua B",
      number: "99",
      city: "Recife",
      state: "PE",
      neighborhood: "Boa Vista",
    });
  });

  it("corrida também ignora coordenada no endereço do cliente", () => {
    expect(toOdAddress(address, "delivery")).not.toHaveProperty("latitude");
    expect(toOdAddress(address, "pickup")).toHaveProperty("latitude", -8.05);
  });
});

describe("achado 5: limpeza do telefone não depende do resto", () => {
  it("/sweep limpa mesmo com a fila falhando", async () => {
    const { handle, calls } = build(
      {},
      {
        od_service_pending_attempts: () => err("boom"),
        od_service_purge_contacts: () => ok(3),
      },
    );
    expect((await handle(sweep())).status).toBe(500);
    expect(calls.some((c) => c.fn === "od_service_purge_contacts")).toBe(true);
  });

  it("/sweep limpa mesmo com exceção no meio da fila", async () => {
    const { handle, calls } = build(
      {},
      {
        od_service_pending_attempts: () => ok([{ dispatch_id: "d-1", kind: "timeout" }]),
        od_service_record_failure: () => {
          throw new Error("rede");
        },
      },
    );
    expect((await handle(sweep())).status).toBe(500);
    expect(calls.some((c) => c.fn === "od_service_purge_contacts")).toBe(true);
  });

  function tickClient(failOn: string) {
    const calls: string[] = [];
    const client: ChannelRpc = {
      rpc: async (fn) => {
        calls.push(fn);
        if (fn === failOn) return { data: null, error: { message: "MP-CHANNEL-503-DISABLED" } };
        return { data: fn.includes("claim") || fn.includes("list") ? [] : 0, error: null };
      },
    };
    return { client, calls };
  }
  const deps = (log: Array<Record<string, unknown>> = []) => ({
    enabled: true,
    client: () => null,
    adapters: new Map([["ifood", { channelCode: "ifood" } as ChannelAdapter]]),
    cronSecret: SECRET,
    log: (event: Record<string, unknown>) => log.push(event),
  });

  it("runTick limpa com a flag de ingestão desligada e devolve o erro", async () => {
    const { client, calls } = tickClient("mobipedidos_channel_list_connections");
    await expect(runTick(deps(), client)).rejects.toThrow("MP-CHANNEL-503-DISABLED");
    expect(calls).toContain("mobipedidos_channel_purge_contacts");
  });

  it("runTick limpa quando a caixa de entrada falha", async () => {
    const { client, calls } = tickClient("mobipedidos_channel_claim_events");
    await expect(runTick(deps(), client)).rejects.toThrow("MP-CHANNEL-503-DISABLED");
    expect(calls).toContain("mobipedidos_channel_purge_contacts");
  });

  it("falha da limpeza não esconde o relatório da rodada", async () => {
    const log: Array<Record<string, unknown>> = [];
    const { client } = tickClient("mobipedidos_channel_purge_contacts");
    await expect(runTick(deps(log), client)).resolves.toMatchObject({ polled: 0 });
    expect(log).toEqual([{ event: "channel_purge_failed", code: "MP-CHANNEL-503-DISABLED" }]);
  });
});

describe("achado 9: segredo do /sweep", () => {
  it("compara por conteúdo e tamanho", () => {
    expect(sameSecret(SECRET, SECRET)).toBe(true);
    expect(sameSecret(SECRET, OTHER_SECRET)).toBe(false);
    expect(sameSecret(SECRET, SECRET.slice(1))).toBe(false);
  });

  it("o handler usa a comparação em tempo constante", async () => {
    const source = readFileSync("supabase/functions/pedidos-logistics/core.ts", "utf8");
    expect(source).toContain("sameSecret(secret, deps.sweepSecret)");
    expect(source).not.toMatch(/secret\s*!==\s*deps\.sweepSecret/);
    const { handle } = build();
    const wrong = new Request(`${FN}/sweep`, {
      method: "POST",
      headers: { "x-sweep-secret": OTHER_SECRET },
    });
    expect((await handle(wrong)).status).toBe(403);
    expect((await handle(sweep())).status).toBe(200);
  });
});

describe("achado 10: pedidos-client-error", () => {
  const URL_ = "https://edge.test/functions/v1/pedidos-client-error";
  const ORIGIN = "https://app.test";
  function make() {
    const calls: Array<Record<string, unknown>> = [];
    const events: Array<Record<string, unknown>> = [];
    const handler = createClientErrorHandler({
      enabled: true,
      client: () => ({
        rpc: (_fn, args) => {
          calls.push(args);
          return Promise.resolve({ data: { logged: true }, error: null });
        },
      }),
      allowedOrigins: [ORIGIN],
      limiter: createMemoryRateLimiter(100, 60_000),
      log: (event) => events.push(event),
    });
    return { handler, calls, events };
  }
  const post = (body: unknown, headers: Record<string, string>) =>
    new Request(URL_, { method: "POST", headers, body: JSON.stringify(body) });
  const valid = { message: "boom", source: "window" };

  it("recusa POST sem Origin ou de origem fora da lista", async () => {
    const { handler, calls } = make();
    for (const headers of [{}, { Origin: "https://evil.test" }]) {
      const res = await handler(post(valid, headers));
      expect(res.status).toBe(403);
      expect(await res.json()).toEqual({ ok: false, code: "MP-CLIENT-403-ORIGIN" });
    }
    expect(calls).toHaveLength(0);
    expect((await handler(post(valid, { Origin: ORIGIN }))).status).toBe(202);
  });

  it("nada de PII chega ao banco nem ao log", async () => {
    const { handler, calls, events } = make();
    const jwt = ["eyJ" + "k".repeat(12), "k".repeat(12), "k".repeat(12)].join(".");
    await handler(
      post(
        {
          message: "falhou para maria@exemplo.test tel (81) 98888-7777 cpf 111.222.333-44",
          stack: `at f (https://app.test/x.js?token=${"k".repeat(10)}:10:20)\nBearer ${"k".repeat(20)} ${jwt}`,
          route: `/acompanhar/${"k".repeat(43)}?telefone=81988887777`,
          source: "window",
          release: "abc123",
        },
        { Origin: ORIGIN },
      ),
    );
    const stored = JSON.stringify([calls[0], events[0]]);
    expect(stored).not.toMatch(/maria@|98888|111\.222|kkkkkkkkkk|81988887777/);
    expect(calls[0].p_message).toBe("falhou para [email] tel [telefone] cpf [documento]");
    expect(calls[0].p_route).toBe("/acompanhar/[token]?[query]");
    expect(calls[0].p_release).toBe("abc123");
  });

  it("mantém o que ajuda a investigar", () => {
    const stack = "TypeError: x\n  at render (https://app.test/assets/index-a1b2c3.js:123:45)";
    expect(scrubPii(stack)).toBe(stack);
    expect(scrubPii("/ops/orders")).toBe("/ops/orders");
    expect(scrubPii("/ops/orders/aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa")).toBe("/ops/orders/[id]");
  });
});

describe("achado 11: rate limit do order-core", () => {
  const ip = (value: string) =>
    clientIp(new Request("https://edge.test/x", { headers: { "cf-connecting-ip": value } }));

  it("IPv6 agrega em /64 e IPv4 fica igual", () => {
    expect(ip("2001:db8:1:2:aaaa:bbbb:cccc:dddd")).toBe("2001:db8:1:2::/64");
    expect(ip("2001:0DB8:0001:0002:0:0:0:1")).toBe("2001:db8:1:2::/64");
    expect(ip("2001:db8:1:2::9")).toBe("2001:db8:1:2::/64");
    expect(ip("2001:db8::1")).toBe("2001:db8:0:0::/64");
    expect(ip("::1")).toBe("0:0:0:0::/64");
    expect(ip("::ffff:1.2.3.4")).toBe("1.2.3.4");
    expect(ip("9.9.9.9")).toBe("9.9.9.9");
    expect(ip("nao:e:ip")).toBe("nao:e:ip");
  });

  it("teto de chaves remove a mais antiga e não zera quem está no limite", () => {
    const limiter = createMemoryRateLimiter(1, 60_000, 2);
    expect(limiter("a", 0).allowed).toBe(true);
    expect(limiter("b", 1).allowed).toBe(true);
    expect(limiter("c", 2).allowed).toBe(true);
    expect(limiter("c", 3).allowed).toBe(false);
    expect(limiter("b", 3).allowed).toBe(false);
    expect(limiter("a", 3).allowed).toBe(true);
  });

  it("janela vencida libera a chave", () => {
    const limiter = createMemoryRateLimiter(1, 10, 2);
    expect(limiter("a", 0).allowed).toBe(true);
    expect(limiter("a", 5).allowed).toBe(false);
    expect(limiter("a", 10).allowed).toBe(true);
  });

  it("checkout tem limite por slug, somado ao limite por IP", async () => {
    const calls: string[] = [];
    const handler = createOrderCoreHandler({
      enabled: true,
      client: () => ({
        rpc: (fn) => {
          calls.push(fn);
          return Promise.resolve({ data: { order_id: "o-1" }, error: null });
        },
      }),
      allowedOrigins: [],
      checkoutLimiter: createMemoryRateLimiter(100, 60_000),
      readLimiter: createMemoryRateLimiter(100, 60_000),
      checkoutSlugLimiter: createMemoryRateLimiter(1, 60_000),
    });
    const checkout = (slug: string, addressIp: string) =>
      new Request("https://edge.test/pedidos-order-core/checkout", {
        method: "POST",
        headers: { "cf-connecting-ip": addressIp },
        body: JSON.stringify({ slug, idempotency_key: "k".repeat(16), payload: {} }),
      });
    expect((await handler(checkout("loja-a", "1.1.1.1"))).status).toBe(201);
    const blocked = await handler(checkout("loja-a", "2.2.2.2"));
    expect(blocked.status).toBe(429);
    expect(blocked.headers.get("Retry-After")).not.toBeNull();
    expect((await handler(checkout("loja-b", "3.3.3.3"))).status).toBe(201);
    expect(calls).toHaveLength(2);
  });
});
