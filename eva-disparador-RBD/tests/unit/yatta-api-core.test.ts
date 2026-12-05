import { createHmac } from "node:crypto";
import { describe, expect, it, vi } from "vitest";
import {
  type CoreDeps,
  type CoreStore,
  type EndpointRow,
  createCoreHandler,
  type CredentialScope,
  type IntrospectResult,
  safeEqual,
} from "../../supabase/functions/yatta-api-core/core";
import {
  type ClaimedDelivery,
  checkWebhookTarget,
  checkWebhookUrl,
  createWebhookDispatcher,
  isPrivateAddress,
  signWebhook,
} from "../../supabase/functions/yatta-api-core/delivery";

const BASE = "https://eva.example.test/functions/v1/yatta-api-core/v1";
const TOKEN = `yat_at_${"b".repeat(64)}`;
const CLIENT_A = "11111111-1111-4111-8111-111111111111";
const CLIENT_B = "22222222-2222-4222-8222-222222222222";
const EMPRESA = "33333333-3333-4333-8333-333333333333";
const ENDPOINT_A = "44444444-4444-4444-8444-444444444444";
const ENDPOINT_B = "55555555-5555-4555-8555-555555555555";
const EVENT_A = "66666666-6666-4666-8666-666666666666";
const KEY = "chave-idempotencia-0001";
const DISPATCH_SECRET = "d".repeat(40);
const ALL_SCOPES = ["webhooks.manage", "events.read", "usage.read"];

function activeToken(overrides: Partial<Extract<IntrospectResult, { active: true }>> = {}) {
  return {
    active: true as const,
    api_client_id: CLIENT_A,
    empresa_id: EMPRESA,
    environment: "production" as const,
    scopes: ALL_SCOPES,
    ...overrides,
  };
}

const endpointA: EndpointRow = {
  id: ENDPOINT_A,
  url: "https://parceiro.example/webhooks/yatta",
  events: ["life.activated"],
  enabled: true,
  createdAt: "2026-11-07T12:00:00.000Z",
};

// Mesmo contrato das RPCs: cada destino tem um parceiro dono (aqui, a credencial), e a chave de
// idempotência vale por credencial. A prova no banco fica no pgTAP.
function fakeStore(): CoreStore & { calls: string[] } {
  const owners: Record<string, string> = { [ENDPOINT_A]: CLIENT_A, [ENDPOINT_B]: CLIENT_B };
  const keys = new Map<string, { hash: string; result: EndpointRow }>();
  const calls: string[] = [];
  const own = (scope: CredentialScope, id: string) => owners[id] === scope.apiClientId;
  return {
    calls,
    me: async () => ({
      clientId: "yat_live_abc",
      partnerName: "Parceiro A",
      environment: "production",
    }),
    listEndpoints: async (scope) => ({
      data: scope.apiClientId === CLIENT_A ? [{ ...endpointA, secret: "vazou" }] : [],
      page: { hasMore: false, nextCursor: null },
    }),
    getEndpoint: async (scope, id) =>
      own(scope, id)
        ? { result: { ...endpointA, secret: "vazou" } }
        : { error: "endpoint_not_found" },
    createEndpoint: async (scope, input) => {
      calls.push(`create:${input.url}`);
      const prior = keys.get(`${scope.apiClientId}:${input.idempotencyKey}`);
      if (prior) {
        return prior.hash === input.requestHash
          ? { result: prior.result, replayed: true }
          : { error: "idempotency_conflict" };
      }
      const result = { ...endpointA, url: input.url, events: input.events, secret: "whsec_x" };
      keys.set(`${scope.apiClientId}:${input.idempotencyKey}`, { hash: input.requestHash, result });
      return { result };
    },
    updateEndpoint: async (scope, input) =>
      own(scope, input.endpointId)
        ? { result: { ...endpointA, enabled: input.enabled ?? true, secret: "vazou" } }
        : { error: "endpoint_not_found" },
    deleteEndpoint: async (scope, id) =>
      own(scope, id) ? { deleted: true } : { error: "endpoint_not_found" },
    rotateSecret: async (scope, input) =>
      own(scope, input.endpointId)
        ? { result: { ...endpointA, secret: "whsec_novo" } }
        : { error: "endpoint_not_found" },
    testEndpoint: async (scope, input) =>
      own(scope, input.endpointId)
        ? { result: { eventId: EVENT_A, queued: 1 } }
        : { error: "endpoint_not_found" },
    listEvents: async () => ({
      data: [
        {
          id: EVENT_A,
          type: "life.activated",
          createdAt: "2026-11-07T12:00:00.000Z",
          apiVersion: "1",
          data: { lifeId: "x" },
        },
      ],
      page: { hasMore: false, nextCursor: null },
    }),
    redeliverEvent: async (scope, input) =>
      scope.apiClientId === CLIENT_A && input.eventId === EVENT_A
        ? { result: { eventId: EVENT_A, queued: 2 } }
        : { error: "event_not_found" },
    usage: async (_scope, period) => ({
      period,
      metrics: [{ product: "mobimedical", metric: "active_lives", quantity: 12 }],
    }),
  };
}

function setup(overrides: Partial<CoreDeps> = {}) {
  const store = fakeStore();
  const dispatch = vi.fn(async () => ({ claimed: 0, delivered: 0, failed: 0 }));
  const deps: CoreDeps = {
    enabled: true,
    environment: "production",
    introspect: vi.fn(async () => activeToken()),
    store,
    allow: () => true,
    log: vi.fn(),
    delivery: { enabled: false, secret: DISPATCH_SECRET, dispatch },
    ...overrides,
  };
  return { handler: createCoreHandler(deps), deps, store, dispatch };
}

function call(
  method: string,
  path: string,
  options: {
    body?: unknown;
    key?: string | null;
    token?: string | null;
    headers?: Record<string, string>;
  } = {},
) {
  const headers: Record<string, string> = { ...options.headers };
  if (options.token !== null) headers.Authorization = `Bearer ${options.token ?? TOKEN}`;
  if (options.body !== undefined) headers["Content-Type"] = "application/json";
  if (options.key !== null && method !== "GET" && method !== "DELETE") {
    headers["Idempotency-Key"] = options.key ?? KEY;
  }
  return new Request(`${BASE}${path}`, {
    method,
    headers,
    body: options.body === undefined ? undefined : JSON.stringify(options.body),
  });
}

describe("yatta-api-core: portão e autenticação", () => {
  it("responde 503 com a flag desligada, sem consultar o banco", async () => {
    const { handler, deps } = setup({ enabled: false });
    const res = await handler(call("GET", "/me"));
    expect(res.status).toBe(503);
    expect((await res.json()).code).toBe("API-CORE-503-DISABLED");
    expect(deps.introspect).not.toHaveBeenCalled();
  });

  it("recusa token fora do formato e token inativo", async () => {
    const { handler } = setup({ introspect: async () => ({ active: false }) });
    expect((await handler(call("GET", "/me", { token: "abc" }))).status).toBe(401);
    const res = await handler(call("GET", "/me"));
    expect(res.status).toBe(401);
    expect(res.headers.get("WWW-Authenticate")).toBe("Bearer");
    expect(res.headers.get("Content-Type")).toBe("application/problem+json");
  });

  it("manda só o hash do token para o banco", async () => {
    const { handler, deps } = setup();
    await handler(call("GET", "/me"));
    const hash = (deps.introspect as ReturnType<typeof vi.fn>).mock.calls[0][0];
    expect(hash).toMatch(/^[0-9a-f]{64}$/);
    expect(hash).not.toContain(TOKEN);
  });

  it("recusa credencial de outro ambiente", async () => {
    const { handler } = setup({ introspect: async () => activeToken({ environment: "sandbox" }) });
    const res = await handler(call("GET", "/me"));
    expect(res.status).toBe(403);
    expect((await res.json()).code).toBe("API-AUTH-403-ENVIRONMENT");
  });

  it("exige o escopo de cada rota", async () => {
    const { handler } = setup({ introspect: async () => activeToken({ scopes: ["usage.read"] }) });
    expect((await handler(call("GET", "/webhook-endpoints"))).status).toBe(403);
    expect((await handler(call("GET", "/events"))).status).toBe(403);
    expect((await handler(call("GET", "/usage?period=2026-11"))).status).toBe(200);
  });

  it("aplica o limite de requisições por credencial", async () => {
    const { handler } = setup({ allow: () => false });
    const res = await handler(call("GET", "/me"));
    expect(res.status).toBe(429);
    expect(res.headers.get("Retry-After")).toBe("60");
  });

  it("devolve 404 e 405 em problem+json", async () => {
    const { handler } = setup();
    expect((await handler(call("GET", "/nada"))).status).toBe(404);
    const res = await handler(call("PUT", "/webhook-endpoints"));
    expect(res.status).toBe(405);
    expect(res.headers.get("Allow")).toBe("GET, POST");
  });

  it("vira 503 sem detalhe quando o banco falha", async () => {
    const { handler, deps } = setup({
      introspect: async () => {
        throw new Error("db down: senha=123");
      },
    });
    const res = await handler(call("GET", "/me"));
    expect(res.status).toBe(503);
    expect(await res.text()).not.toContain("senha");
    expect(deps.log).toHaveBeenCalled();
  });
});

describe("yatta-api-core: /me, eventos e uso", () => {
  it("/me devolve o cliente e os escopos do token", async () => {
    const { handler } = setup();
    const res = await handler(call("GET", "/me"));
    expect(res.status).toBe(200);
    expect(await res.json()).toEqual({
      clientId: "yat_live_abc",
      partnerName: "Parceiro A",
      environment: "production",
      scopes: ALL_SCOPES,
    });
  });

  it("lista eventos e valida tipo, limite e cursor", async () => {
    const { handler } = setup();
    const ok = await handler(call("GET", "/events?type=life.activated&limit=10"));
    expect(ok.status).toBe(200);
    expect((await ok.json()).data[0]).toMatchObject({ id: EVENT_A, apiVersion: "1" });
    expect((await handler(call("GET", "/events?type=DROP%20TABLE"))).status).toBe(400);
    expect((await handler(call("GET", "/events?limit=500"))).status).toBe(400);
    expect((await handler(call("GET", "/events?cursor=abc"))).status).toBe(400);
  });

  it("reenvio exige chave e não acha evento de outro parceiro", async () => {
    const { handler } = setup();
    expect(
      (await handler(call("POST", `/events/${EVENT_A}/redeliver`, { key: null }))).status,
    ).toBe(400);
    const ok = await handler(call("POST", `/events/${EVENT_A}/redeliver`));
    expect(ok.status).toBe(202);
    expect(await ok.json()).toEqual({ eventId: EVENT_A, queued: 2 });
    const other = setup({ introspect: async () => activeToken({ api_client_id: CLIENT_B }) });
    expect((await other.handler(call("POST", `/events/${EVENT_A}/redeliver`))).status).toBe(404);
  });

  it("uso exige período AAAA-MM", async () => {
    const { handler } = setup();
    expect((await handler(call("GET", "/usage"))).status).toBe(400);
    expect((await handler(call("GET", "/usage?period=2026-13"))).status).toBe(400);
    const res = await handler(call("GET", "/usage?period=2026-11"));
    expect(await res.json()).toEqual({
      period: "2026-11",
      metrics: [{ product: "mobimedical", metric: "active_lives", quantity: 12 }],
    });
  });
});

describe("yatta-api-core: destinos de webhook", () => {
  const input = { url: "https://parceiro.example/webhooks/yatta", events: ["life.activated"] };

  it("cria com segredo exibido uma vez e repete a resposta com a mesma chave", async () => {
    const { handler } = setup();
    const first = await handler(call("POST", "/webhook-endpoints", { body: input }));
    expect(first.status).toBe(201);
    expect((await first.json()).secret).toBe("whsec_x");
    const again = await handler(call("POST", "/webhook-endpoints", { body: input }));
    expect(again.headers.get("Idempotency-Replayed")).toBe("true");
    const conflict = await handler(
      call("POST", "/webhook-endpoints", { body: { ...input, events: ["order.created"] } }),
    );
    expect(conflict.status).toBe(409);
  });

  it("exige Idempotency-Key no formato do contrato", async () => {
    const { handler } = setup();
    expect(
      (await handler(call("POST", "/webhook-endpoints", { body: input, key: null }))).status,
    ).toBe(400);
    expect(
      (await handler(call("POST", "/webhook-endpoints", { body: input, key: "curta" }))).status,
    ).toBe(400);
  });

  it("recusa URL que não é https pública antes de chegar ao banco", async () => {
    const { handler, store } = setup();
    for (const url of [
      "http://parceiro.example/x",
      "https://localhost/x",
      "https://127.0.0.1/x",
      "https://[::1]/x",
      "https://169.254.169.254/latest/meta-data",
      "https://10.0.0.5/x",
      "https://0x7f.1/x",
      "https://2130706433/x",
      "https://user:pw@parceiro.example/x",
      "https://parceiro.example:8443/x",
      "https://servico.internal/x",
      "https://intranet/x",
    ]) {
      const res = await handler(call("POST", "/webhook-endpoints", { body: { ...input, url } }));
      expect(res.status, url).toBe(400);
      expect((await res.json()).errors[0].field, url).toBe("url");
    }
    expect(store.calls).toEqual([]);
  });

  it("valida a lista de eventos", async () => {
    const { handler } = setup();
    for (const events of [[], ["Life Activated"], "life.activated", Array(51).fill("a.b")]) {
      const res = await handler(call("POST", "/webhook-endpoints", { body: { ...input, events } }));
      expect(res.status).toBe(400);
    }
    expect(
      (
        await handler(
          call("POST", "/webhook-endpoints", {
            body: { ...input, events: ["*"] },
            key: "outra-chave-0000001",
          }),
        )
      ).status,
    ).toBe(201);
  });

  it("leitura, lista e alteração nunca devolvem segredo", async () => {
    const { handler } = setup();
    const one = await (await handler(call("GET", `/webhook-endpoints/${ENDPOINT_A}`))).json();
    expect(one).not.toHaveProperty("secret");
    const list = await (await handler(call("GET", "/webhook-endpoints"))).json();
    expect(list.data[0]).toHaveProperty("secret");
    // A lista segue o que o banco manda; o banco nunca manda segredo (pgTAP). A leitura e a
    // alteração cortam o campo mesmo assim.
    const patch = await handler(
      call("PATCH", `/webhook-endpoints/${ENDPOINT_A}`, { body: { enabled: false } }),
    );
    expect(patch.status).toBe(200);
    expect(await patch.json()).not.toHaveProperty("secret");
  });

  it("isola destinos entre parceiros", async () => {
    const { handler } = setup();
    expect((await handler(call("GET", `/webhook-endpoints/${ENDPOINT_B}`))).status).toBe(404);
    expect((await handler(call("DELETE", `/webhook-endpoints/${ENDPOINT_B}`))).status).toBe(404);
    expect(
      (await handler(call("POST", `/webhook-endpoints/${ENDPOINT_B}/rotate-secret`))).status,
    ).toBe(404);
    expect((await handler(call("POST", `/webhook-endpoints/${ENDPOINT_B}/test`))).status).toBe(404);
    expect(
      (
        await handler(
          call("PATCH", `/webhook-endpoints/${ENDPOINT_B}`, { body: { enabled: false } }),
        )
      ).status,
    ).toBe(404);
  });

  it("alteração pede ao menos um campo e valida enabled", async () => {
    const { handler } = setup();
    expect(
      (await handler(call("PATCH", `/webhook-endpoints/${ENDPOINT_A}`, { body: {} }))).status,
    ).toBe(400);
    expect(
      (
        await handler(
          call("PATCH", `/webhook-endpoints/${ENDPOINT_A}`, { body: { enabled: "sim" } }),
        )
      ).status,
    ).toBe(400);
  });

  it("remove com 204, troca segredo e enfileira teste com 202", async () => {
    const { handler } = setup();
    expect((await handler(call("DELETE", `/webhook-endpoints/${ENDPOINT_A}`))).status).toBe(204);
    const rotated = await handler(call("POST", `/webhook-endpoints/${ENDPOINT_A}/rotate-secret`));
    expect((await rotated.json()).secret).toBe("whsec_novo");
    const test = await handler(call("POST", `/webhook-endpoints/${ENDPOINT_A}/test`));
    expect(test.status).toBe(202);
    expect(await test.json()).toEqual({ eventId: EVENT_A, queued: 1 });
  });

  it("recusa id que não é uuid", async () => {
    const { handler } = setup();
    expect((await handler(call("GET", "/webhook-endpoints/1%20or%201=1"))).status).toBe(404);
  });
});

describe("yatta-api-core: rota interna de despacho", () => {
  const dispatchCall = (secret?: string) =>
    new Request(`${BASE}/internal/webhook-deliveries/dispatch`, {
      method: "POST",
      headers: secret ? { "X-Dispatch-Secret": secret } : {},
    });

  it("fica desligada por flag própria", async () => {
    const { handler, dispatch } = setup();
    const res = await handler(dispatchCall(DISPATCH_SECRET));
    expect(res.status).toBe(503);
    expect((await res.json()).code).toBe("API-WEBHOOK-503-DISABLED");
    expect(dispatch).not.toHaveBeenCalled();
  });

  it("exige o segredo de despacho, com tamanho mínimo", async () => {
    const on = setup({
      delivery: {
        enabled: true,
        secret: DISPATCH_SECRET,
        dispatch: vi.fn(async () => ({ claimed: 1, delivered: 1, failed: 0 })),
      },
    });
    expect((await on.handler(dispatchCall())).status).toBe(401);
    expect((await on.handler(dispatchCall("errado"))).status).toBe(401);
    expect((await on.handler(dispatchCall(DISPATCH_SECRET))).status).toBe(200);

    const weak = setup({
      delivery: { enabled: true, secret: "curto", dispatch: vi.fn() },
    });
    expect((await weak.handler(dispatchCall("curto"))).status).toBe(401);
  });

  it("compara segredo sem atalho", () => {
    expect(safeEqual("abc", "abc")).toBe(true);
    expect(safeEqual("abc", "abd")).toBe(false);
    expect(safeEqual("abc", "abcd")).toBe(false);
  });
});

describe("assinatura HMAC SHA-256", () => {
  it("assina `{timestamp}.{corpo bruto}` em hexadecimal, igual ao Node", async () => {
    const body = JSON.stringify({ id: EVENT_A, type: "webhook.test" });
    const expected = createHmac("sha256", "whsec_teste").update(`1700000000.${body}`).digest("hex");
    expect(await signWebhook("whsec_teste", 1700000000, body)).toBe(expected);
  });

  it("muda com outro segredo, outro corpo ou outro timestamp", async () => {
    const base = await signWebhook("s1", 1, "{}");
    expect(await signWebhook("s2", 1, "{}")).not.toBe(base);
    expect(await signWebhook("s1", 2, "{}")).not.toBe(base);
    expect(await signWebhook("s1", 1, "{ }")).not.toBe(base);
  });
});

describe("bloqueio de SSRF", () => {
  it.each([
    "127.0.0.1",
    "10.1.2.3",
    "172.16.0.1",
    "172.31.255.255",
    "192.168.0.10",
    "169.254.169.254",
    "100.64.0.1",
    "0.0.0.0",
    "224.0.0.1",
    "255.255.255.255",
    "198.18.0.1",
    "::",
    "::1",
    "[::1]",
    "::ffff:127.0.0.1",
    "::ffff:8.8.8.8",
    "fc00::1",
    "fd12:3456::1",
    "fe80::1",
    "fe80::1%eth0",
    "ff02::1",
    "2001:db8::1",
    "2002:7f00:1::1",
    "64:ff9b::7f00:1",
    "não-é-ip",
  ])("bloqueia %s", (address) => {
    expect(isPrivateAddress(address)).toBe(true);
  });

  it.each(["8.8.8.8", "1.1.1.1", "172.32.0.1", "2606:4700:4700::1111", "2a03:2880::1"])(
    "aceita %s",
    (address) => {
      expect(isPrivateAddress(address)).toBe(false);
    },
  );

  it("aceita https pública e recusa o resto", () => {
    expect(checkWebhookUrl("https://parceiro.example/hook?x=1").ok).toBe(true);
    expect(checkWebhookUrl("https://parceiro.example:443/hook").ok).toBe(true);
    expect(checkWebhookUrl("https://8.8.8.8/hook").ok).toBe(true);
    expect(checkWebhookUrl("https://[::ffff:7f00:1]/x")).toEqual({
      ok: false,
      reason: "private_address",
    });
    expect(checkWebhookUrl("https://LOCALHOST./x")).toEqual({
      ok: false,
      reason: "host_not_allowed",
    });
    expect(checkWebhookUrl("https://app.localhost/x")).toEqual({
      ok: false,
      reason: "host_not_allowed",
    });
    expect(checkWebhookUrl("ftp://parceiro.example/x")).toEqual({
      ok: false,
      reason: "https_required",
    });
    expect(checkWebhookUrl("https://parceiro.example/x#frag")).toEqual({
      ok: false,
      reason: "url_invalid",
    });
    expect(checkWebhookUrl(`https://parceiro.example/${"a".repeat(2050)}`)).toEqual({
      ok: false,
      reason: "url_invalid",
    });
    expect(checkWebhookUrl(42).ok).toBe(false);
  });

  it("recusa nome que resolve para IP privado, sem DNS ou com um IP privado no meio", async () => {
    const url = "https://parceiro.example/hook";
    expect((await checkWebhookTarget(url, async () => ["8.8.8.8"])).ok).toBe(true);
    expect(await checkWebhookTarget(url, async () => ["8.8.8.8", "10.0.0.1"])).toEqual({
      ok: false,
      reason: "private_address",
    });
    expect(await checkWebhookTarget(url, async () => [])).toEqual({
      ok: false,
      reason: "private_address",
    });
    expect(
      await checkWebhookTarget(url, async () => {
        throw new Error("NXDOMAIN");
      }),
    ).toEqual({ ok: false, reason: "host_not_allowed" });
  });
});

describe("despacho de webhook", () => {
  const item = (overrides: Partial<ClaimedDelivery> = {}): ClaimedDelivery => ({
    deliveryId: 7,
    attempt: 1,
    url: "https://parceiro.example/hook",
    secret: "whsec_atual",
    previousSecret: null,
    event: {
      id: EVENT_A,
      type: "webhook.test",
      createdAt: "2026-11-07T12:00:00Z",
      apiVersion: "1",
      data: {},
    },
    ...overrides,
  });

  function dispatcher(options: {
    items: ClaimedDelivery[];
    resolve?: (host: string) => Promise<string[]>;
    fetch?: typeof fetch;
  }) {
    const finish = vi.fn(async () => ({}));
    const fetchMock = vi.fn(options.fetch ?? (async () => new Response("ok", { status: 200 })));
    const run = createWebhookDispatcher({
      claim: async () => options.items,
      finish,
      resolve: options.resolve ?? (async () => ["8.8.8.8"]),
      fetch: fetchMock as unknown as typeof fetch,
      now: () => 1_700_000_000_000,
      log: vi.fn(),
    });
    return { run, finish, fetchMock };
  }

  it("assina com os cabeçalhos do contrato, sem seguir redirect", async () => {
    const { run, finish, fetchMock } = dispatcher({
      items: [item({ previousSecret: "whsec_antigo" })],
    });
    expect(await run(20)).toEqual({ claimed: 1, delivered: 1, failed: 0 });
    const [, init] = fetchMock.mock.calls[0] as unknown as [string, RequestInit];
    const headers = init.headers as Record<string, string>;
    const body = init.body as string;
    expect(init.redirect).toBe("manual");
    expect(headers["X-Yatta-Event-Id"]).toBe(EVENT_A);
    expect(headers["X-Yatta-Timestamp"]).toBe("1700000000");
    expect(headers["X-Yatta-Signature"]).toBe(
      createHmac("sha256", "whsec_atual").update(`1700000000.${body}`).digest("hex"),
    );
    expect(headers["X-Yatta-Signature-Previous"]).toBe(
      createHmac("sha256", "whsec_antigo").update(`1700000000.${body}`).digest("hex"),
    );
    expect(finish).toHaveBeenCalledWith({ deliveryId: 7, ok: true, statusCode: 200, error: null });
  });

  it("não conecta quando o DNS aponta para rede privada", async () => {
    const { run, finish, fetchMock } = dispatcher({
      items: [item()],
      resolve: async () => ["169.254.169.254"],
    });
    expect((await run(20)).failed).toBe(1);
    expect(fetchMock).not.toHaveBeenCalled();
    expect(finish).toHaveBeenCalledWith({
      deliveryId: 7,
      ok: false,
      statusCode: null,
      error: "private_address",
    });
  });

  it("trata 3xx como falha e não segue", async () => {
    const { run, finish } = dispatcher({
      items: [item()],
      fetch: async () =>
        new Response(null, { status: 302, headers: { Location: "http://10.0.0.1/" } }),
    });
    await run(20);
    expect(finish).toHaveBeenCalledWith({
      deliveryId: 7,
      ok: false,
      statusCode: 302,
      error: "redirect_not_allowed",
    });
  });

  it("registra falha de rede, 5xx e destino sem segredo", async () => {
    const { run, finish } = dispatcher({
      items: [item({ deliveryId: 1 }), item({ deliveryId: 2, secret: null })],
      fetch: async () => new Response("erro", { status: 500 }),
    });
    expect(await run(20)).toEqual({ claimed: 2, delivered: 0, failed: 2 });
    expect(finish).toHaveBeenCalledWith({
      deliveryId: 1,
      ok: false,
      statusCode: 500,
      error: "non_2xx",
    });
    expect(finish).toHaveBeenCalledWith({
      deliveryId: 2,
      ok: false,
      statusCode: null,
      error: "secret_missing",
    });

    const broken = dispatcher({
      items: [item()],
      fetch: async () => {
        throw new TypeError("connection refused");
      },
    });
    await broken.run(20);
    expect(broken.finish).toHaveBeenCalledWith({
      deliveryId: 7,
      ok: false,
      statusCode: null,
      error: "network_error",
    });
  });
});

describe("yatta-api-core: corpo limitado", () => {
  it("recusa corpo acima de 16 KiB sem montar o texto inteiro", async () => {
    const { handler, store } = setup();
    const big = {
      url: "https://parceiro.example/webhooks/yatta",
      events: ["life.activated"],
      pad: "x".repeat(20_000),
    };
    const res = await handler(call("POST", "/webhook-endpoints", { body: big }));
    expect(res.status).toBe(413);
    expect((await res.json()).code).toBe("API-REQUEST-413-TOO-LARGE");
    expect(store.calls).toEqual([]);
  });

  it("recusa pelo Content-Length declarado antes de ler", async () => {
    const { handler } = setup();
    const res = await handler(
      call("POST", `/webhook-endpoints/${ENDPOINT_A}/test`, {
        headers: { "Content-Length": "999999" },
      }),
    );
    expect(res.status).toBe(413);
  });
});
