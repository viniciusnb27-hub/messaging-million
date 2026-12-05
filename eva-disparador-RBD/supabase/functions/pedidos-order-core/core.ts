// MobiPedidos Order Core no banco da EVA (schema pedidos).
//
// Rotas públicas (verify_jwt = false), atendidas com a service role porque o
// pre-request da API da EVA recusa chamadas anônimas:
//   POST /checkout          {"slug", "idempotency_key", "payload"} -> mobipedidos_create_order
//   GET  /storefront?slug=  -> mobipedidos_public_storefront (cardápio publicado; único com cache
//                              público curto + ETag/304, ver STOREFRONT_CACHE_CONTROL)
//   GET  /track?token=      -> mobipedidos_track_order (rastreio sem PII)
//   GET  /payment-options?slug= -> se a loja aceita Pix online (flag EVA_MOBIPEDIDOS_PIX_ENABLED)
//   POST /pix               {"token", "document"} -> gera o Pix depois do commit (pix.ts)
//   GET  /pix-status?token= -> espera da confirmação
// Nunca aceita ids de tenant/restaurante, nunca devolve erro cru do banco e
// fica desligada até EVA_PEDIDOS_ORDER_CORE_ENABLED=true.

import { openConsumerPix, PixError, validConsumerDocument } from "./pix.ts";
import type { PixProviderFactory } from "../_shared/pedidos-pix/provider.ts";

export type RpcResult = { data: unknown; error: { message?: string; code?: string } | null };
export type RpcClient = {
  rpc: (fn: string, args: Record<string, unknown>) => PromiseLike<RpcResult>;
};

export type RateLimitResult = { allowed: boolean; retryAfterSeconds: number };
export type RateLimiter = (key: string, now: number) => RateLimitResult | Promise<RateLimitResult>;

export type OrderCoreDeps = {
  enabled: boolean;
  /** Lazily creates the service-role client (schema pedidos); null when not configured. */
  client: () => RpcClient | null;
  /** Browser origins allowed by CORS (PEDIDOS_APP_ORIGINS). Empty = no CORS grant. */
  allowedOrigins: string[];
  checkoutLimiter: RateLimiter;
  readLimiter: RateLimiter;
  /** Pix do consumidor (EVA_MOBIPEDIDOS_PIX_ENABLED). Desligado: não aparece nem cria pedido ou cobrança. */
  pixEnabled?: boolean;
  /** Gateway da conta da rota. Só existe com a flag ligada. */
  pixProviders?: PixProviderFactory;
  now?: () => number;
  /** Server-side error sink; receives only codes, never request bodies. */
  log?: (event: Record<string, unknown>) => void;
  /** Teto de checkout por loja, somado ao teto por IP. */
  checkoutSlugLimiter?: RateLimiter;
};

const MAX_BODY_BYTES = 64 * 1024;
const SLUG_PATTERN = /^[a-z0-9]+(?:-[a-z0-9]+)*$/;
const TOKEN_PATTERN = /^[A-Za-z0-9_-]{43}$/;
const IDEMPOTENCY_PATTERN = /^[A-Za-z0-9._:-]{16,200}$/;
const CODE_PATTERN = /^MP-[A-Z]+-([1-5][0-9]{2})-[A-Z_]+$/;
const BODY_KEYS = new Set(["slug", "idempotency_key", "payload"]);

// Cache só da vitrine (GET /storefront com 200). O JSON é o cardápio publicado da loja, sem dado
// de cliente (pedidos.mobipedidos_public_storefront: restaurante, horários, zonas e categorias),
// e a loja vem só da URL (?slug=), então a chave de cache já é por loja. 30 s de frescor e mais
// 60 s servindo o anterior enquanto revalida: mudança no cardápio aparece em até ~1,5 min, e o
// checkout revalida preço, aberto/fechado e entrega no servidor de qualquer jeito.
// Todo o resto (checkout, rastreio, Pix, erros) continua no-store.
export const STOREFRONT_MAX_AGE_SECONDS = 30;
export const STOREFRONT_STALE_WHILE_REVALIDATE_SECONDS = 60;
export const STOREFRONT_CACHE_CONTROL = `public, max-age=${STOREFRONT_MAX_AGE_SECONDS}, stale-while-revalidate=${STOREFRONT_STALE_WHILE_REVALIDATE_SECONDS}`;
const PIX_BODY_KEYS = new Set(["token", "document"]);

type Route =
  | "checkout"
  | "storefront"
  | "track"
  | "payment-options"
  | "pix"
  | "pix-status"
  | "unknown";
const METHOD_BY_ROUTE: Record<Exclude<Route, "unknown">, string> = {
  checkout: "POST",
  storefront: "GET",
  track: "GET",
  "payment-options": "GET",
  pix: "POST",
  "pix-status": "GET",
};

/** Fixed-window, in-memory, per-key limiter (per edge instance). */
export function createMemoryRateLimiter(
  limit: number,
  windowMs: number,
  maxKeys = 10_000,
): (key: string, now: number) => RateLimitResult {
  const buckets = new Map<string, { count: number; resetAt: number }>();
  return (key, now) => {
    // O Map fica em ordem de resetAt (janela fixa, sem renovar chave viva): o primeiro é o mais antigo.
    for (const [k, bucket] of buckets) {
      if (bucket.resetAt > now) break;
      buckets.delete(k);
    }
    const current = buckets.get(key);
    if (!current) {
      // Chave nova no teto derruba só a mais antiga: quem está no limite continua no limite.
      if (buckets.size >= maxKeys) {
        const oldest = buckets.keys().next();
        if (!oldest.done) buckets.delete(oldest.value);
      }
      buckets.set(key, { count: 1, resetAt: now + windowMs });
      return { allowed: true, retryAfterSeconds: 0 };
    }
    if (current.count >= limit) {
      return {
        allowed: false,
        retryAfterSeconds: Math.max(1, Math.ceil((current.resetAt - now) / 1000)),
      };
    }
    current.count += 1;
    return { allowed: true, retryAfterSeconds: 0 };
  };
}

/**
 * Limite compartilhado entre instâncias da edge (RPC pedidos.mobipedidos_rate_limit_hit, janela fixa).
 * Falha aberta: se a RPC cair ou responder lixo, cai no limitador em memória, para o banco nunca
 * derrubar o checkout. Só liga com PEDIDOS_RATE_LIMIT_SHARED=true.
 */
export function createSharedRateLimiter(
  client: () => RpcClient | null,
  limit: number,
  windowMs: number,
  fallback: RateLimiter,
  log: (event: Record<string, unknown>) => void = () => {},
): RateLimiter {
  const windowSeconds = Math.min(3600, Math.max(1, Math.ceil(windowMs / 1000)));
  return async (key, now) => {
    const rpc = client();
    if (!rpc) return fallback(key, now);
    try {
      const { data, error } = await rpc.rpc("mobipedidos_rate_limit_hit", {
        p_key: key.slice(0, 200),
        p_limit: limit,
        p_window_seconds: windowSeconds,
      });
      if (!error && isRecord(data) && typeof data.allowed === "boolean") {
        const retry = Number(data.retry_after_seconds);
        return {
          allowed: data.allowed,
          retryAfterSeconds: data.allowed
            ? 0
            : Number.isFinite(retry) && retry >= 1
              ? Math.ceil(retry)
              : 1,
        };
      }
      log({ event: "rate_limit_shared_failed", code: error?.code ?? "bad_shape" });
    } catch {
      log({ event: "rate_limit_shared_failed", code: "exception" });
    }
    return fallback(key, now);
  };
}

/** Client IP as seen by the platform edge (Cloudflare header first). */
// Só o cf-connecting-ip da borda (mesma regra do cadastro do paciente):
// x-forwarded-for e x-real-ip vêm do cliente e furariam o rate limit.
export function clientIp(req: Request): string {
  const ip = req.headers.get("cf-connecting-ip")?.trim();
  return ip ? rateLimitAddress(ip) : "unknown";
}

/** IPv6 agrega em /64: um assinante recebe o prefixo inteiro e trocaria de endereço à vontade. */
function rateLimitAddress(ip: string): string {
  if (!ip.includes(":")) return ip;
  const address = ip.toLowerCase().split("%")[0];
  const mapped = /^::ffff:(\d{1,3}(?:\.\d{1,3}){3})$/.exec(address);
  if (mapped) return mapped[1];
  const [head, tail, extra] = address.split("::");
  if (extra !== undefined) return address;
  const left = head ? head.split(":") : [];
  const right = tail ? tail.split(":") : [];
  const missing = 8 - left.length - right.length;
  if (tail === undefined ? missing !== 0 : missing < 1) return address;
  const groups = [...left, ...Array<string>(missing).fill("0"), ...right];
  if (!groups.every((group) => /^[0-9a-f]{1,4}$/.test(group))) return address;
  return `${groups
    .slice(0, 4)
    .map((group) => group.replace(/^0+(?=.)/, ""))
    .join(":")}::/64`;
}

/** HTTP status for an MP-* code; anything unrecognised is a 500. */
export function statusForCode(code: string): number {
  const match = CODE_PATTERN.exec(code);
  if (!match) return 500;
  const status = Number(match[1]);
  return status >= 400 && status <= 599 ? status : 500;
}

export function routeOf(req: Request): Route {
  const path = new URL(req.url).pathname.replace(/\/+$/, "");
  if (path.endsWith("/checkout")) return "checkout";
  if (path.endsWith("/storefront")) return "storefront";
  if (path.endsWith("/track")) return "track";
  if (path.endsWith("/payment-options")) return "payment-options";
  if (path.endsWith("/pix-status")) return "pix-status";
  if (path.endsWith("/pix")) return "pix";
  return "unknown";
}

function corsHeaders(
  req: Request,
  allowedOrigins: string[],
  method: string,
): Record<string, string> {
  const origin = req.headers.get("Origin");
  const headers: Record<string, string> = { Vary: "Origin" };
  if (origin && allowedOrigins.includes(origin)) {
    headers["Access-Control-Allow-Origin"] = origin;
    headers["Access-Control-Allow-Methods"] = `${method}, OPTIONS`;
    headers["Access-Control-Allow-Headers"] = "authorization, apikey, content-type, x-client-info";
    headers["Access-Control-Max-Age"] = "600";
  }
  return headers;
}

/** ETag forte: SHA-256 (base64url) do corpo exato da resposta, então muda com qualquer campo. */
export async function storefrontEtag(body: string): Promise<string> {
  const digest = new Uint8Array(
    await crypto.subtle.digest("SHA-256", new TextEncoder().encode(body)),
  );
  const b64 = btoa(String.fromCharCode(...digest))
    .replace(/\+/g, "-")
    .replace(/\//g, "_")
    .replace(/=+$/, "");
  return `"${b64}"`;
}

/** If-None-Match usa comparação fraca (RFC 9110 13.1.2): aceita lista, "*" e o prefixo W/. */
export function etagMatches(header: string | null, etag: string): boolean {
  if (!header) return false;
  const opaque = etag.replace(/^W\//, "");
  return header
    .split(",")
    .map((tag) => tag.trim())
    .some((tag) => tag === "*" || tag.replace(/^W\//, "") === opaque);
}

function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === "object" && value !== null && !Array.isArray(value);
}

export function createOrderCoreHandler(deps: OrderCoreDeps) {
  const now = deps.now ?? (() => Date.now());
  const log = deps.log ?? (() => {});

  return async (req: Request): Promise<Response> => {
    const route = routeOf(req);
    const method = route === "unknown" ? "GET" : METHOD_BY_ROUTE[route];
    const json = (status: number, body: unknown, extra: Record<string, string> = {}) =>
      new Response(JSON.stringify(body), {
        status,
        headers: {
          ...corsHeaders(req, deps.allowedOrigins, method),
          "Content-Type": "application/json; charset=utf-8",
          "Cache-Control": "no-store",
          "X-Content-Type-Options": "nosniff",
          ...extra,
        },
      });
    const fail = (code: string, extra: Record<string, string> = {}) =>
      json(statusForCode(code), { ok: false, code }, extra);

    if (route === "unknown") return fail("MP-ORDER-404-ROUTE");
    if (req.method === "OPTIONS") {
      return new Response(null, {
        status: 204,
        headers: corsHeaders(req, deps.allowedOrigins, method),
      });
    }
    if (!deps.enabled) return fail("MP-ORDER-503-DISABLED");
    if (req.method !== method) return fail("MP-ORDER-405-METHOD", { Allow: `${method}, OPTIONS` });

    const limiter =
      route === "checkout" || route === "pix" ? deps.checkoutLimiter : deps.readLimiter;
    const limit = await limiter(`${route}:${clientIp(req)}`, now());
    if (!limit.allowed) {
      return fail("MP-ORDER-429-RATE_LIMIT", { "Retry-After": String(limit.retryAfterSeconds) });
    }

    // Sem a flag o Pix nem é consultado: a loja segue só com pagamento na entrega.
    if (route === "payment-options" && !deps.pixEnabled) return json(200, { online_pix: false });
    // /pix-status fica de fora: quem já tem cobrança aberta continua vendo a situação.
    if (route === "pix" && !deps.pixEnabled) return fail("MP-PAY-503-DISABLED");

    let fn: string;
    let args: Record<string, unknown>;
    if (route === "pix") {
      let body: unknown;
      try {
        const raw = await req.text();
        if (new TextEncoder().encode(raw).byteLength > MAX_BODY_BYTES) {
          return fail("MP-ORDER-413-PAYLOAD_TOO_LARGE");
        }
        body = JSON.parse(raw);
      } catch {
        return fail("MP-ORDER-400-PAYLOAD");
      }
      if (!isRecord(body) || Object.keys(body).some((key) => !PIX_BODY_KEYS.has(key))) {
        return fail("MP-ORDER-400-PAYLOAD");
      }
      const { token, document } = body;
      if (typeof token !== "string" || !TOKEN_PATTERN.test(token)) {
        return fail("MP-TRACK-404-NOT_FOUND");
      }
      if (!validConsumerDocument(document)) return fail("MP-PAY-400-DOCUMENT");
      const client = deps.client();
      if (!client || !deps.pixProviders) {
        log({ event: "pedidos_order_core.misconfigured" });
        return fail("MP-ORDER-503-UNAVAILABLE");
      }
      try {
        return json(
          200,
          await openConsumerPix({
            client,
            providers: deps.pixProviders,
            token,
            document,
            now: now(),
            log,
          }),
        );
      } catch (error) {
        if (error instanceof PixError) return fail(error.code);
        log({ event: "pedidos_order_core.pix_exception" });
        return fail("MP-PAY-503-UNAVAILABLE");
      }
    } else if (route === "checkout") {
      const declaredLength = Number(req.headers.get("content-length") ?? "0");
      if (Number.isFinite(declaredLength) && declaredLength > MAX_BODY_BYTES) {
        return fail("MP-ORDER-413-PAYLOAD_TOO_LARGE");
      }
      let raw: string;
      try {
        raw = await req.text();
      } catch {
        return fail("MP-ORDER-400-PAYLOAD");
      }
      if (new TextEncoder().encode(raw).byteLength > MAX_BODY_BYTES) {
        return fail("MP-ORDER-413-PAYLOAD_TOO_LARGE");
      }
      let body: unknown;
      try {
        body = JSON.parse(raw);
      } catch {
        return fail("MP-ORDER-400-PAYLOAD");
      }
      if (!isRecord(body) || Object.keys(body).some((key) => !BODY_KEYS.has(key))) {
        return fail("MP-ORDER-400-PAYLOAD");
      }
      const { slug, idempotency_key: idempotencyKey, payload } = body;
      if (typeof slug !== "string" || slug.length > 120 || !SLUG_PATTERN.test(slug)) {
        return fail("MP-STORE-404-NOT_FOUND");
      }
      const slugLimit = await deps.checkoutSlugLimiter?.(`checkout-slug:${slug}`, now());
      if (slugLimit && !slugLimit.allowed) {
        return fail("MP-ORDER-429-RATE_LIMIT", {
          "Retry-After": String(slugLimit.retryAfterSeconds),
        });
      }
      if (
        typeof idempotencyKey !== "string" ||
        !IDEMPOTENCY_PATTERN.test(idempotencyKey) ||
        !isRecord(payload)
      ) {
        return fail("MP-ORDER-400-PAYLOAD");
      }
      if (payload.payment_method === "online" && !deps.pixEnabled) {
        return fail("MP-PAY-503-DISABLED");
      }
      fn = "mobipedidos_create_order";
      args = { p_slug: slug, p_idempotency_key: idempotencyKey, p_payload: payload };
    } else if (route === "storefront" || route === "payment-options") {
      const slug = new URL(req.url).searchParams.get("slug") ?? "";
      if (slug.length > 120 || !SLUG_PATTERN.test(slug)) return fail("MP-STORE-404-NOT_FOUND");
      fn = route === "storefront" ? "mobipedidos_public_storefront" : "mobipedidos_payment_options";
      args = { p_slug: slug };
    } else if (route === "pix-status") {
      const token = new URL(req.url).searchParams.get("token") ?? "";
      if (!TOKEN_PATTERN.test(token)) return fail("MP-TRACK-404-NOT_FOUND");
      fn = "mobipedidos_pix_status";
      args = { p_tracking_token: token };
    } else {
      const token = new URL(req.url).searchParams.get("token") ?? "";
      if (!TOKEN_PATTERN.test(token)) return fail("MP-TRACK-404-NOT_FOUND");
      fn = "mobipedidos_track_order";
      args = { p_tracking_token: token };
    }

    const client = deps.client();
    if (!client) {
      log({ event: "pedidos_order_core.misconfigured" });
      return fail("MP-ORDER-503-UNAVAILABLE");
    }

    let result: RpcResult;
    try {
      result = await client.rpc(fn, args);
    } catch {
      log({ event: "pedidos_order_core.rpc_exception", route });
      return fail("MP-ORDER-503-UNAVAILABLE");
    }

    if (result.error) {
      const message = typeof result.error.message === "string" ? result.error.message : "";
      if (CODE_PATTERN.test(message)) return fail(message);
      log({ event: "pedidos_order_core.rpc_error", route, pg_code: result.error.code ?? null });
      return fail("MP-ORDER-500-INTERNAL");
    }
    if (route === "checkout") {
      if (!isRecord(result.data) || typeof result.data.order_id !== "string") {
        log({ event: "pedidos_order_core.bad_receipt" });
        return fail("MP-ORDER-500-INTERNAL");
      }
      return json(201, result.data);
    }
    if (!isRecord(result.data)) {
      return fail(
        route === "storefront" || route === "payment-options"
          ? "MP-STORE-404-NOT_FOUND"
          : "MP-TRACK-404-NOT_FOUND",
      );
    }
    if (route === "storefront") {
      const body = JSON.stringify(result.data);
      const etag = await storefrontEtag(body);
      const headers: Record<string, string> = {
        ...corsHeaders(req, deps.allowedOrigins, method),
        "Cache-Control": STOREFRONT_CACHE_CONTROL,
        ETag: etag,
        "X-Content-Type-Options": "nosniff",
      };
      if (etagMatches(req.headers.get("If-None-Match"), etag)) {
        return new Response(null, { status: 304, headers });
      }
      return new Response(body, {
        status: 200,
        headers: { ...headers, "Content-Type": "application/json; charset=utf-8" },
      });
    }
    return json(200, result.data);
  };
}

export function parseOrigins(value: string | undefined): string[] {
  return (value ?? "")
    .split(",")
    .map((origin) => origin.trim())
    .filter((origin) => origin && origin !== "*");
}

export function positiveInt(value: string | undefined, fallback: number): number {
  const parsed = Number(value);
  return Number.isInteger(parsed) && parsed > 0 ? parsed : fallback;
}
