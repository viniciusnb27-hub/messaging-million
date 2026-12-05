// Edge pedidos-od-ordering: MobiPedidos como Ordering Application do Open Delivery v1.7.1.
// PDVs e integradores (Software Service) consomem os pedidos da loja por aqui.
//
//   POST /oauth/token                       client_credentials (form ou JSON); rate limit por IP
//   GET  /v1/events:polling                 eventos não confirmados da loja do token
//   POST /v1/events/acknowledgment          confirma eventos (até 100)
//   GET  /v1/orders/{orderId}               Order do Open Delivery
//   POST /v1/orders/{orderId}/{acao}        confirm, preparing, readyForPickup, dispatch,
//                                           pickedUp, delivered, requestCancellation
//   POST /webhook-sweep                     worker (x-sweep-secret): webhook de saída assinado e retenção
//
// A loja vem sempre do token, resolvida no banco: nenhuma rota aceita loja vinda do corpo ou da URL.
// Desligada até EVA_PEDIDOS_OD_ORDERING_ENABLED=true e runtime_flags.od_ordering_enabled.
// O log recebe só códigos e ids técnicos, nunca corpo de pedido, token ou segredo.
import {
  hostResolvesPublic,
  CANCEL_CODES,
  EVENT_TYPES,
  type Json,
  type OurOrder,
  safeWebhookUrl,
  sha256Hex,
  signBody,
  toOdOrder,
} from "./od.ts";

export interface RpcResult {
  data: unknown;
  error: { message?: string; code?: string } | null;
}
export interface RpcClient {
  rpc(fn: string, args: Record<string, unknown>): PromiseLike<RpcResult>;
}
export interface Limiter {
  check(key: string): { allowed: boolean; retryAfterSeconds: number };
}

export interface OrderingDeps {
  enabled: boolean;
  service: () => RpcClient | null;
  fetchFn: typeof fetch;
  sweepSecret: string | null;
  /** URL pública da função (sem barra final). Sem ela, deriva da própria requisição. */
  publicBaseUrl?: string | null;
  tokenLimiter: Limiter;
  /** Resolve A e AAAA do host do webhook. Sem ela, nenhum webhook sai (falha fechada). */
  resolveHost?: (host: string) => Promise<string[]>;
  webhookTimeoutMs?: number;
  log?: (event: Json) => void;
}

const MAX_BODY = 64 * 1024;
const FN = "/pedidos-od-ordering";
const ACTIONS = new Set([
  "confirm",
  "preparing",
  "readyForPickup",
  "dispatch",
  "pickedUp",
  "delivered",
  "requestCancellation",
]);
const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const JSON_HEADERS = {
  "content-type": "application/json; charset=utf-8",
  "cache-control": "no-store",
};

function json(status: number, body: unknown): Response {
  return new Response(JSON.stringify(body), { status, headers: JSON_HEADERS });
}

/** Error da spec: {title, status} em application/problem+json. */
export function problem(
  status: number,
  title: string,
  extra: Record<string, string> = {},
): Response {
  return new Response(JSON.stringify({ title, status }), {
    status,
    headers: { ...JSON_HEADERS, "content-type": "application/problem+json", ...extra },
  });
}

function clientIp(req: Request): string {
  return (
    req.headers.get("cf-connecting-ip")?.trim() || req.headers.get("x-real-ip")?.trim() || "unknown"
  );
}

function sameSecret(a: string, b: string): boolean {
  const left = new TextEncoder().encode(a);
  const right = new TextEncoder().encode(b);
  if (left.length !== right.length) return false;
  let diff = 0;
  for (let i = 0; i < left.length; i += 1) diff |= left[i] ^ right[i];
  return diff === 0;
}

async function readBody(req: Request): Promise<string | null> {
  const declared = Number(req.headers.get("content-length") ?? "0");
  if (declared > MAX_BODY) return null;
  const text = await req.text();
  return new TextEncoder().encode(text).length > MAX_BODY ? null : text;
}

function bearer(req: Request): string | null {
  const m = /^Bearer\s+(\S+)$/i.exec(req.headers.get("authorization") ?? "");
  return m ? m[1] : null;
}

type RpcOutcome = { data?: unknown; error?: { status: number; title: string } };

export function createOrderingHandler(deps: OrderingDeps) {
  const log = (e: Json) => deps.log?.(e);

  async function call(fn: string, args: Record<string, unknown>): Promise<RpcOutcome> {
    const client = deps.service();
    if (!client) return { error: { status: 503, title: "Service unavailable" } };
    const { data, error } = await client.rpc(fn, args);
    if (error) {
      log({ at: "rpc", fn, code: error.code ?? null });
      const m = /^MP-[A-Z]+-(\d{3})-/.exec(error.message ?? "");
      const status = m ? Number(m[1]) : 500;
      return {
        error: { status, title: status === 503 ? "Service unavailable" : "Internal error" },
      };
    }
    return (data ?? {}) as RpcOutcome;
  }

  function fail(o: RpcOutcome): Response {
    const e = o.error ?? { status: 500, title: "Internal error" };
    const extra: Record<string, string> = {};
    if (e.status === 401) extra["www-authenticate"] = 'Bearer error="invalid_token"';
    if (e.status === 429) extra["retry-after"] = "60";
    return problem(e.status, e.title, extra);
  }

  function baseUrl(url: URL): string {
    if (deps.publicBaseUrl) return deps.publicBaseUrl.replace(/\/+$/, "");
    const i = url.pathname.indexOf(FN);
    return url.origin + (i >= 0 ? url.pathname.slice(0, i + FN.length) : "");
  }

  async function ipHash(req: Request): Promise<string> {
    return (await sha256Hex(clientIp(req))).slice(0, 32);
  }

  async function token(req: Request): Promise<Response> {
    const ip = clientIp(req);
    const limit = deps.tokenLimiter.check(ip);
    if (!limit.allowed)
      return problem(429, "Too many requests", { "retry-after": String(limit.retryAfterSeconds) });
    const raw = await readBody(req);
    if (raw === null) return problem(400, "Body too large");
    let form: Record<string, string> = {};
    const type = req.headers.get("content-type") ?? "";
    if (type.includes("application/json")) {
      try {
        const parsed = JSON.parse(raw);
        if (parsed && typeof parsed === "object" && !Array.isArray(parsed))
          form = Object.fromEntries(
            Object.entries(parsed as Record<string, unknown>).map(([k, v]) => [k, String(v ?? "")]),
          );
      } catch {
        return problem(400, "Invalid body");
      }
    } else {
      form = Object.fromEntries(new URLSearchParams(raw));
    }
    // client_secret_basic também é aceito.
    const basic = /^Basic\s+(\S+)$/i.exec(req.headers.get("authorization") ?? "");
    if (basic && !form.client_id) {
      try {
        const [id, secret] = atob(basic[1]).split(":");
        form.client_id = decodeURIComponent(id ?? "");
        form.client_secret = decodeURIComponent(secret ?? "");
      } catch {
        return problem(400, "Invalid credentials header");
      }
    }
    if (form.grant_type !== "client_credentials") return problem(400, "unsupported_grant_type");
    if (!form.client_id || !form.client_secret) return problem(400, "invalid_request");
    const out = await call("mobipedidos_od_issue_token", {
      p_client_id: form.client_id,
      p_client_secret: form.client_secret,
      p_ip_hash: await ipHash(req),
    });
    if (out.error) return fail(out);
    return json(200, out.data);
  }

  async function polling(req: Request, url: URL): Promise<Response> {
    const t = bearer(req);
    if (!t) return problem(401, "Missing token", { "www-authenticate": "Bearer" });
    const types = url.searchParams
      .getAll("eventType")
      .flatMap((v) => v.split(","))
      .map((v) => v.trim())
      .filter(Boolean);
    if (types.length > 15 || types.some((v) => !(EVENT_TYPES as readonly string[]).includes(v)))
      return problem(400, "Invalid eventType");
    const out = await call("mobipedidos_od_poll_events", {
      p_token: t,
      p_event_types: types,
      p_ip_hash: await ipHash(req),
    });
    if (out.error) return fail(out);
    const events = Array.isArray(out.data) ? (out.data as Json[]) : [];
    if (events.length === 0)
      return new Response(null, { status: 204, headers: { "cache-control": "no-store" } });
    const base = baseUrl(url);
    return json(
      200,
      events.map((e) => ({ ...e, orderURL: `${base}/v1/orders/${String(e.orderId)}` })),
    );
  }

  async function acknowledgment(req: Request): Promise<Response> {
    const t = bearer(req);
    if (!t) return problem(401, "Missing token", { "www-authenticate": "Bearer" });
    const raw = await readBody(req);
    if (raw === null) return problem(400, "Body too large");
    let body: unknown;
    try {
      body = JSON.parse(raw);
    } catch {
      return problem(400, "Invalid body");
    }
    if (
      !Array.isArray(body) ||
      body.length === 0 ||
      body.length > 100 ||
      body.some((e) => !e || typeof e !== "object" || !UUID.test(String((e as Json).id ?? "")))
    )
      return problem(400, "Invalid acknowledgment body");
    const out = await call("mobipedidos_od_ack_events", {
      p_token: t,
      p_events: body.map((e) => ({ id: String((e as Json).id) })),
      p_ip_hash: await ipHash(req),
    });
    if (out.error) return fail(out);
    return new Response(null, { status: 202, headers: { "cache-control": "no-store" } });
  }

  async function getOrder(req: Request, orderId: string): Promise<Response> {
    const t = bearer(req);
    if (!t) return problem(401, "Missing token", { "www-authenticate": "Bearer" });
    if (!UUID.test(orderId)) return problem(400, "Invalid orderId");
    const out = await call("mobipedidos_od_get_order", {
      p_token: t,
      p_order_id: orderId,
      p_ip_hash: await ipHash(req),
    });
    if (out.error) return fail(out);
    return json(200, toOdOrder(out.data as OurOrder));
  }

  async function action(req: Request, orderId: string, name: string): Promise<Response> {
    const t = bearer(req);
    if (!t) return problem(401, "Missing token", { "www-authenticate": "Bearer" });
    if (!UUID.test(orderId)) return problem(400, "Invalid orderId");
    const raw = await readBody(req);
    if (raw === null) return problem(400, "Body too large");
    let body: Json = {};
    if (raw.trim()) {
      try {
        const parsed = JSON.parse(raw);
        if (!parsed || typeof parsed !== "object" || Array.isArray(parsed))
          return problem(400, "Invalid body");
        body = parsed as Json;
      } catch {
        return problem(400, "Invalid body");
      }
    }
    let reason: string | null = null;
    if (name === "requestCancellation") {
      const code = String(body.code ?? "");
      const mode = String(body.mode ?? "");
      if (
        !(CANCEL_CODES as readonly string[]).includes(code) ||
        !["AUTO", "MANUAL"].includes(mode) ||
        typeof body.reason !== "string"
      )
        return problem(400, "Invalid cancellation body");
      reason = code;
    }
    const out = await call("mobipedidos_od_order_action", {
      p_token: t,
      p_order_id: orderId,
      p_action: name,
      p_reason_code: reason,
      p_request_id: req.headers.get("x-request-id")?.slice(0, 120) ?? null,
      p_ip_hash: await ipHash(req),
    });
    if (out.error) return fail(out);
    return new Response(null, { status: 202, headers: { "cache-control": "no-store" } });
  }

  async function deliver(item: Json): Promise<{ ok: boolean; status: number }> {
    const url = safeWebhookUrl(String(item.webhook_url ?? ""));
    if (!url) return { ok: false, status: 0 };
    // SSRF por DNS: o nome precisa resolver só para endereço público, conferido antes do fetch.
    if (!deps.resolveHost || !(await hostResolvesPublic(url.hostname, deps.resolveHost)))
      return { ok: false, status: 0 };
    const secretOut = await deps.service()?.rpc("mobipedidos_od_webhook_secret", {
      p_credential_id: item.credential_id,
    });
    const secret = typeof secretOut?.data === "string" ? secretOut.data : null;
    if (!secret) return { ok: false, status: 0 };
    const event = item.event as Json;
    const payload = JSON.stringify({
      ...event,
      orderURL: `${deps.publicBaseUrl ?? ""}/v1/orders/${String(event.orderId)}`,
      sourceAppId: item.app_id,
    });
    const controller = new AbortController();
    const timer = setTimeout(() => controller.abort(), deps.webhookTimeoutMs ?? 5000);
    try {
      const res = await deps.fetchFn(url.toString(), {
        method: "POST",
        redirect: "manual",
        signal: controller.signal,
        headers: {
          "content-type": "application/json",
          "X-App-Id": String(item.app_id ?? ""),
          "X-App-MerchantId": String(item.restaurant_id ?? ""),
          "X-App-Signature": await signBody(secret, payload),
        },
        body: payload,
      });
      await res.body?.cancel();
      return { ok: res.status >= 200 && res.status < 300, status: res.status };
    } catch {
      return { ok: false, status: 0 };
    } finally {
      clearTimeout(timer);
    }
  }

  async function sweep(req: Request): Promise<Response> {
    const given = req.headers.get("x-sweep-secret") ?? "";
    if (!deps.sweepSecret || !given || !sameSecret(given, deps.sweepSecret))
      return problem(403, "Forbidden");
    const client = deps.service();
    if (!client) return problem(503, "Service unavailable");
    const claimed = await client.rpc("mobipedidos_od_webhook_claim", { p_limit: 50 });
    if (claimed.error) return problem(503, "Service unavailable");
    const items = Array.isArray(claimed.data) ? (claimed.data as Json[]) : [];
    let sent = 0;
    let failed = 0;
    for (const item of items) {
      const r = await deliver(item);
      if (r.ok) sent += 1;
      else failed += 1;
      await client.rpc("mobipedidos_od_webhook_finish", {
        p_credential_id: item.credential_id,
        p_event_id: (item.event as Json).eventId,
        p_ok: r.ok,
        p_http_status: r.status,
      });
    }
    await client.rpc("mobipedidos_od_purge", {});
    log({ at: "sweep", claimed: items.length, sent, failed });
    return json(200, { claimed: items.length, sent, failed });
  }

  return async function handle(req: Request): Promise<Response> {
    if (!deps.enabled) return problem(503, "Service unavailable");
    const url = new URL(req.url);
    const i = url.pathname.indexOf(FN);
    const path =
      (i >= 0 ? url.pathname.slice(i + FN.length) : url.pathname).replace(/\/+$/, "") || "/";
    try {
      if (req.method === "POST" && path === "/oauth/token") return await token(req);
      if (req.method === "GET" && path === "/v1/events:polling") return await polling(req, url);
      if (req.method === "POST" && path === "/v1/events/acknowledgment")
        return await acknowledgment(req);
      if (req.method === "POST" && path === "/webhook-sweep") return await sweep(req);
      const m = /^\/v1\/orders\/([^/]+)(?:\/([A-Za-z]+))?$/.exec(path);
      if (m && req.method === "GET" && !m[2]) return await getOrder(req, m[1]);
      if (m && req.method === "POST" && m[2] && ACTIONS.has(m[2]))
        return await action(req, m[1], m[2]);
      return problem(404, "Not found");
    } catch (e) {
      log({ at: "handler", error: e instanceof Error ? e.name : "unknown" });
      return problem(500, "Internal error");
    }
  };
}
