import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";
import {
  createLogisticsHandler,
  createMemoryLimiter,
  type LogisticsDeps,
  type RpcClient,
  type RpcResult,
} from "../../supabase/functions/pedidos-logistics/core";
import { FakeFoodyService } from "../../supabase/functions/pedidos-logistics/fake";
import {
  isProviderId,
  OD_PARTNERS,
  providerFor,
} from "../../supabase/functions/pedidos-logistics/providers";

const FN = "https://eva.example.test/functions/v1/pedidos-logistics";
const STORE = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa";
const EXTRA = ["husky", "machine", "pickngo", "mottu"] as const;

const ok = (data: unknown): RpcResult => ({ data, error: null });
const profile = {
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

function build(provider: string, endpoints: LogisticsDeps["endpoints"]) {
  const calls: Array<{ fn: string; args: Record<string, unknown> }> = [];
  const service: RpcClient = {
    rpc: async (fn, args) => {
      calls.push({ fn, args });
      if (fn === "od_service_quote_context")
        return ok({
          enabled: true,
          restaurant_id: STORE,
          restaurant_name: "Pizzaria",
          provider,
          fallback_mode: "zone",
          quote_ttl_seconds: 300,
          has_credentials: true,
          profile,
        });
      if (fn === "od_service_get_credentials")
        return ok({ provider, client_id: "cid", client_secret: "partner-secret-0001" });
      if (fn === "od_service_store_quote")
        return ok({ delivery_quote_id: "q-1", fee_cents: args.p_fee_cents });
      if (fn === "od_service_put_provider_credentials")
        return ok({ webhook_token: args.p_webhook_token });
      return ok(null);
    },
  };
  const user: RpcClient = { rpc: async () => ok(true) };
  const fake = new FakeFoodyService({
    baseUrl: "https://parceiro.fake/v1",
    clientId: "cid",
    clientSecret: "partner-secret-0001",
    merchantId: STORE,
    restaurantId: STORE,
    hookToken: "0123456789abcdef0123456789abcdef",
    deliver: async () => new Response(null, { status: 200 }),
  });
  const handle = createLogisticsHandler({
    enabled: true,
    service: () => service,
    user: () => user,
    fetchFn: fake.fetch,
    baseUrl: "https://freemobi.fake/v1",
    endpoints,
    allowedOrigins: [],
    sweepSecret: "sweep-secret",
    quoteLimiter: createMemoryLimiter(100, 60_000),
    quoteSlugLimiter: createMemoryLimiter(100, 60_000),
  });
  return { handle, calls, fake };
}

const post = (path: string, body: unknown, headers: Record<string, string> = {}) =>
  new Request(`${FN}${path}`, {
    method: "POST",
    headers: { "content-type": "application/json", ...headers },
    body: JSON.stringify(body),
  });

describe("parceiros OD Logistics (linhas de configuração)", () => {
  it("todos os parceiros são provedores e nenhum depende de código próprio", () => {
    for (const id of EXTRA) {
      expect(isProviderId(id)).toBe(true);
      const p = providerFor(id);
      expect(p.id).toBe(id);
      expect(p.vaultChannel).toBe(id);
      expect(p.availabilityAuth).toBe(true);
      expect(p.webhookTokenAllowed).toBe(true);
    }
    expect(providerFor("freemobi").availabilityAuth).toBe(false);
  });

  it("Husky: validade do token de 7 dias e URLs públicas anotadas; demais sem URL", () => {
    expect(providerFor("husky").maxTokenTtlSeconds).toBe(604_800);
    const husky = OD_PARTNERS.find((p) => p.id === "husky")!;
    expect(husky.docs.baseUrl).toBe("https://opendelivery.gohusky.net/logistic");
    expect(husky.docs.sandboxUrl).toBe("https://sandbox.opendelivery.gohusky.net/logistic");
    for (const id of ["machine", "pickngo", "mottu"]) {
      const c = OD_PARTNERS.find((p) => p.id === id)!;
      expect(c.docs.baseUrl).toBeNull();
      expect(c.docs.note).toMatch(/credencial por e-mail/);
    }
  });

  it("flags e lista de provedores da migration batem com a configuração", () => {
    const sql = readFileSync(
      "supabase/migrations/20261110870000_eva_od_logistics_providers.sql",
      "utf8",
    );
    for (const p of OD_PARTNERS) {
      expect(sql).toContain(`'${p.id}'`);
      if (p.flagKey) expect(sql).toContain(`('${p.flagKey}', false`);
    }
    expect(sql).toContain("p.provider || '_delivery_enabled'");
  });
});

describe.each(EXTRA)("cotação e credencial (%s)", (id) => {
  it("usa a URL do próprio parceiro com Bearer", async () => {
    const t = build(id, { [id]: { baseUrl: "https://parceiro.fake/v1" } });
    const res = await t.handle(post("/quote", { slug: "pizzaria", subtotal_cents: 4000, address }));
    expect(await res.json()).toMatchObject({ mode: "quote" });
    const call = t.fake.calls.find((c) => c.path.endsWith("/logistics/availability"))!;
    expect(call.authorization).toMatch(/^Bearer /);
  });

  it("sem URL no ambiente: plano B, nunca usa a URL de outro provedor", async () => {
    const t = build(id, {});
    const res = await t.handle(post("/quote", { slug: "pizzaria", subtotal_cents: 4000, address }));
    expect(await res.json()).toMatchObject({ mode: "zone", reason: "not_configured" });
    expect(t.fake.calls).toHaveLength(0);
  });

  it("PUT /credentials grava no cofre do parceiro e devolve só o token do gatilho", async () => {
    const t = build(id, {});
    const res = await t.handle(
      new Request(`${FN}/credentials`, {
        method: "PUT",
        headers: { "content-type": "application/json", authorization: "Bearer jwt" },
        body: JSON.stringify({
          restaurant_id: STORE,
          client_id: "cid",
          client_secret: "partner-secret-0001",
          provider: id,
        }),
      }),
    );
    const body = await res.json();
    expect(res.status).toBe(200);
    expect(body).toMatchObject({ has_credentials: true, provider: id });
    expect(body.webhook_token).toMatch(/^[0-9a-f]{48}$/);
    expect(JSON.stringify(body)).not.toContain("partner-secret");
    expect(t.calls.find((c) => c.fn === "od_service_put_provider_credentials")!.args).toMatchObject(
      { p_provider: id },
    );
  });
});

describe("saúde por loja e provedor", () => {
  it("grava sucesso na cotação e erro quando o parceiro cai", async () => {
    const t = build("husky", { husky: { baseUrl: "https://parceiro.fake/v1" } });
    await t.handle(post("/quote", { slug: "pizzaria", subtotal_cents: 4000, address }));
    expect(t.calls.find((c) => c.fn === "od_service_record_provider_health")!.args).toMatchObject({
      p_restaurant_id: STORE,
      p_provider: "husky",
      p_ok: true,
    });
    t.fake.down = true;
    await t.handle(post("/quote", { slug: "pizzaria", subtotal_cents: 4000, address }));
    const last = t.calls.filter((c) => c.fn === "od_service_record_provider_health").at(-1)!;
    expect(last.args).toMatchObject({ p_provider: "husky", p_ok: false });
    expect(String(last.args.p_error_code)).toMatch(/^[A-Z_]+$/);
  });
});

describe("token do gatilho: header preferido, query só legado, rotação", () => {
  const TOKEN = "0123456789abcdef0123456789abcdef";
  const PREV = "fedcba9876543210fedcba9876543210";
  const evt = {
    deliveryId: "d-1",
    orderId: "cccccccc-cccc-4ccc-8ccc-cccccccccccc",
    event: { type: "ORDER_PICKED", datetime: "2026-11-08T10:00:00Z" },
  };

  function hook(provider: string, prev: string | null) {
    const applied: unknown[] = [];
    const service: RpcClient = {
      rpc: async (fn, args) => {
        if (fn === "od_service_restaurant_for_webhook")
          return ok({
            found: true,
            restaurant_id: STORE,
            provider,
            client_secret: "partner-secret-0001",
            webhook_token: TOKEN,
            webhook_token_prev: prev,
          });
        if (fn === "od_service_apply_event") applied.push(args);
        return ok({ duplicate: false, applied: true });
      },
    };
    const handle = createLogisticsHandler({
      enabled: true,
      service: () => service,
      user: () => service,
      fetchFn: fetch,
      baseUrl: null,
      allowedOrigins: [],
      sweepSecret: null,
      quoteLimiter: createMemoryLimiter(100, 60_000),
      quoteSlugLimiter: createMemoryLimiter(100, 60_000),
    });
    const send = (query: string, headers: Record<string, string>) =>
      handle(
        new Request(`${FN}/deliveryUpdate/${STORE}${query}`, {
          method: "POST",
          headers: { "content-type": "application/json", ...headers },
          body: JSON.stringify(evt),
        }),
      );
    return { send, applied };
  }

  it("Husky: header vale; query não vale", async () => {
    const t = hook("husky", null);
    expect((await t.send("", { "x-webhook-token": TOKEN })).status).toBe(200);
    expect((await t.send(`?token=${TOKEN}`, {})).status).toBe(403);
    expect((await t.send("", { "x-webhook-token": "errado-errado-errado-1234" })).status).toBe(403);
  });

  it("Foody: query ainda vale como legado, header também", async () => {
    const t = hook("foody", null);
    expect((await t.send(`?token=${TOKEN}`, {})).status).toBe(200);
    expect((await t.send("", { "x-webhook-token": TOKEN })).status).toBe(200);
  });

  it("rotação: token anterior vale na janela; fora dela o banco não o devolve", async () => {
    const inside = hook("husky", PREV);
    expect((await inside.send("", { "x-webhook-token": PREV })).status).toBe(200);
    expect((await inside.send("", { "x-webhook-token": TOKEN })).status).toBe(200);
    const outside = hook("husky", null);
    expect((await outside.send("", { "x-webhook-token": PREV })).status).toBe(403);
  });

  it("POST /webhook-token/rotate devolve só o token novo e a janela", async () => {
    const calls: Array<{ fn: string; args: Record<string, unknown> }> = [];
    const rpc: RpcClient = {
      rpc: async (fn, args) => {
        calls.push({ fn, args });
        if (fn === "od_service_rotate_webhook_token")
          return ok({
            webhook_token: args.p_new_token,
            previous_valid_until: "2026-11-09T10:00:00Z",
          });
        return ok(true);
      },
    };
    const handle = createLogisticsHandler({
      enabled: true,
      service: () => rpc,
      user: () => rpc,
      fetchFn: fetch,
      baseUrl: null,
      allowedOrigins: [],
      sweepSecret: null,
      quoteLimiter: createMemoryLimiter(100, 60_000),
      quoteSlugLimiter: createMemoryLimiter(100, 60_000),
    });
    const call = (provider: string) =>
      handle(
        new Request(`${FN}/webhook-token/rotate`, {
          method: "POST",
          headers: { "content-type": "application/json", authorization: "Bearer jwt" },
          body: JSON.stringify({ restaurant_id: STORE, provider }),
        }),
      );
    const res = await call("husky");
    const body = await res.json();
    expect(res.status).toBe(200);
    expect(body).toMatchObject({ provider: "husky", previous_valid_until: "2026-11-09T10:00:00Z" });
    expect(body.webhook_token).toMatch(/^[0-9a-f]{48}$/);
    expect((await call("freemobi")).status).toBe(400);
  });
});
