// Edge pedidos-logistics: Freemobi e Foody Delivery como Logistic Service (Open Delivery). Flags desligadas.
// O provedor da loja vem de pedidos.delivery_profiles.provider; providers.ts concentra as diferenças.
// Rotas (relativas à função):
//   POST /quote                       público, cotação do frete no checkout (rate limit, CORS por origem)
//   GET  /tracking/{token}            público, etapas da entrega externa para o cliente
//   POST /deliveryUpdate[/{restaurantId}]  webhook do Logistic Service (X-App-Signature, HMAC SHA256;
//                                     Foody também aceita ?token= da loja, ver providers.ts)
//   POST /logistics/confirmationCode  webhook do código de confirmação (mesma assinatura)
//   POST /dispatch /cancel /ready /problem /status   usuário (JWT) com papel de despacho
//   PUT  /credentials                 dono/admin grava clientId/clientSecret no Vault
//   POST /sweep                       worker/cron (cabeçalho x-sweep-secret): envia, cancela, avisa "pronto", limpa telefones
// A chamada à Freemobi é sempre pós-commit. O segredo nunca sai desta função: não vai a log, resposta nem tabela.
import {
  constantTimeEqual,
  eventDedupeKey,
  expectedConfirmationCode,
  isDeliveryEvent,
  type AttemptContext,
  type Json,
  OdClient,
  OdError,
  type Profile,
  verifySignature,
} from "./od.ts";
import { clientIp, createMemoryRateLimiter } from "../pedidos-order-core/core.ts";
import {
  isProviderId,
  type LogisticsProvider,
  type ProviderId,
  providerFor,
  usesWebhookToken,
} from "./providers.ts";

export interface RpcResult {
  data: unknown;
  error: { message: string } | null;
}
/** Campos que a edge lê das funções `od_service_*` e `mobipedidos_od_*`. */
interface RpcData {
  applied: boolean;
  attempt_no: number;
  client_id: string;
  client_secret: string;
  confirmation_code_required: boolean;
  dispatch_id: string;
  enabled: boolean;
  fallback_mode: string;
  found: boolean;
  has_credentials: boolean;
  order_id: string;
  previous_valid_until: string | null;
  profile: unknown;
  // Provedor do perfil de logística da loja (pedidos.delivery_profiles.provider).
  provider: string | null;
  quote_ttl_seconds: number;
  restaurant_id: string;
  restaurant_name: string;
  skip: boolean;
  state: string;
  // Token do webhook do provedor (atual e o anterior, válido até previous_valid_until).
  webhook_token: string | null;
  webhook_token_prev: string | null;
  zone_fee_cents: number | null;
}

export interface RpcClient {
  rpc(fn: string, args: Record<string, unknown>): PromiseLike<RpcResult>;
}

export interface Limiter {
  check(key: string): { allowed: boolean; retryAfterSeconds: number };
}

export function createMemoryLimiter(
  limit: number,
  windowMs: number,
  now: () => number = Date.now,
  maxKeys = 10_000,
): Limiter {
  const hit = createMemoryRateLimiter(limit, windowMs, maxKeys);
  return { check: (key) => hit(key, now()) };
}

/** Comparação em tempo constante: não revela quantos caracteres do segredo acertaram. */
export function sameSecret(a: string, b: string): boolean {
  const left = new TextEncoder().encode(a);
  const right = new TextEncoder().encode(b);
  if (left.length !== right.length) return false;
  let diff = 0;
  for (let i = 0; i < left.length; i += 1) diff |= left[i] ^ right[i];
  return diff === 0;
}

export interface LogisticsDeps {
  enabled: boolean;
  service: () => RpcClient | null;
  user: (authorization: string) => RpcClient | null;
  fetchFn: typeof fetch;
  baseUrl: string | null; // Freemobi. Do ambiente, nunca da loja (sem SSRF por tenant)
  tokenUrl?: string | null;
  foody?: { baseUrl: string | null; tokenUrl?: string | null }; // Foody, também do ambiente
  /** Demais operadores (Husky, Machine, Pick n Go, Mottu): URLs do ambiente, por id do provedor. */
  endpoints?: Partial<Record<ProviderId, { baseUrl: string | null; tokenUrl?: string | null }>>;
  allowedOrigins: string[];
  sweepSecret: string | null;
  quoteLimiter: Limiter;
  /** Teto por loja, somado ao teto por IP: protege a cota da Freemobi de muitos IPs. */
  quoteSlugLimiter: Limiter;
  now?: () => Date;
  log?: (event: Json) => void;
}

const JSON_HEADERS = {
  "content-type": "application/json; charset=utf-8",
  "cache-control": "no-store",
};

export function statusForCode(message: string): number {
  const m = /^MP-[A-Z]+-(\d{3})-/.exec(message);
  const status = m ? Number(m[1]) : 500;
  return status >= 400 && status < 600 ? status : 500;
}

function json(status: number, body: unknown, extra: Record<string, string> = {}): Response {
  return new Response(JSON.stringify(body), { status, headers: { ...JSON_HEADERS, ...extra } });
}

// Erro de webhook no formato Error da spec Open Delivery (title + status), mantendo o código interno.
function problem(status: number, code: string, title = code): Response {
  return new Response(JSON.stringify({ title, status, code }), {
    status,
    headers: { ...JSON_HEADERS, "content-type": "application/problem+json" },
  });
}

function codeOf(message: string): string {
  const m = /^(MP-[A-Z]+-\d{3}-[A-Z_]+)/.exec(message);
  return m ? m[1] : "MP-DELIVERY-500-INTERNAL";
}

function isUuid(v: unknown): v is string {
  return (
    typeof v === "string" &&
    /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(v)
  );
}

function randomToken(): string {
  const bytes = crypto.getRandomValues(new Uint8Array(24));
  return Array.from(bytes, (b) => b.toString(16).padStart(2, "0")).join("");
}

export function createLogisticsHandler(deps: LogisticsDeps) {
  const now = deps.now ?? (() => new Date());
  const cacheScope = {};
  const log = (e: Json) => deps.log?.(e);

  function cors(req: Request): Record<string, string> {
    const origin = req.headers.get("origin");
    if (origin && deps.allowedOrigins.includes(origin)) {
      return {
        "access-control-allow-origin": origin,
        "access-control-allow-headers": "content-type, authorization",
        "access-control-allow-methods": "GET, POST, PUT, OPTIONS",
        vary: "Origin",
      };
    }
    return { vary: "Origin" };
  }

  async function rpc(
    client: RpcClient,
    fn: string,
    args: Record<string, unknown>,
  ): Promise<{ data: RpcData; error: string | null }> {
    const r = await client.rpc(fn, args);
    return { data: r.data as RpcData, error: r.error ? r.error.message : null };
  }

  function endpointOf(provider: LogisticsProvider): {
    baseUrl: string | null;
    tokenUrl?: string | null;
  } {
    const own = deps.endpoints?.[provider.id];
    if (own) return own;
    if (provider.id === "freemobi") return deps;
    if (provider.id === "foody") return deps.foody ?? { baseUrl: null };
    return { baseUrl: null }; // parceiro sem URL no ambiente: plano B, nunca cai na URL de outro
  }

  // Saúde por loja e provedor (alerta de canal caído lê pedidos_private.delivery_provider_health).
  // Melhor esforço: falha ao gravar nunca derruba cotação nem envio.
  async function health(
    service: RpcClient,
    restaurantId: string,
    provider: LogisticsProvider,
    ok: boolean,
    code?: string,
  ): Promise<void> {
    try {
      await rpc(service, "od_service_record_provider_health", {
        p_restaurant_id: restaurantId,
        p_provider: provider.id,
        p_ok: ok,
        p_error_code: ok ? null : (code ?? "ERROR"),
      });
    } catch {
      // saúde é só observação
    }
  }

  // Cliente do provedor da loja (o banco devolve o provedor junto das credenciais do cofre).
  async function odClient(
    service: RpcClient,
    restaurantId: string,
  ): Promise<{ client: OdClient; provider: LogisticsProvider } | null> {
    const c = await rpc(service, "od_service_get_credentials", { p_restaurant_id: restaurantId });
    const provider = providerFor(c.data?.provider);
    const { baseUrl, tokenUrl: tokenOverride } = endpointOf(provider);
    if (!baseUrl) return null;
    const id = c.data?.client_id;
    const secret = c.data?.client_secret;
    if (c.error || typeof id !== "string" || typeof secret !== "string" || !id || !secret)
      return null;
    const tokenUrl = tokenOverride ?? new URL("/oauth/token", baseUrl).toString();
    return {
      provider,
      client: new OdClient(
        {
          restaurantId,
          baseUrl,
          tokenUrl,
          credentials: { clientId: id, clientSecret: secret },
          fetchFn: deps.fetchFn,
          maxTokenTtlSeconds: provider.maxTokenTtlSeconds,
          availabilityAuth: provider.availabilityAuth,
        },
        cacheScope,
      ),
    };
  }

  // ---- Cotação ------------------------------------------------------------
  async function quote(req: Request, headers: Record<string, string>): Promise<Response> {
    const service = deps.service();
    if (!service) return json(503, { code: "MP-DELIVERY-503-UNAVAILABLE" }, headers);
    const rateLimited = (retryAfterSeconds: number) =>
      json(
        429,
        { code: "MP-DELIVERY-429-RATE_LIMIT" },
        { ...headers, "retry-after": String(retryAfterSeconds) },
      );
    const limit = deps.quoteLimiter.check(clientIp(req));
    if (!limit.allowed) return rateLimited(limit.retryAfterSeconds);

    const body = (await req.json().catch(() => null)) as Json | null;
    const addr = body?.address as Json | undefined;
    const subtotal = body?.subtotal_cents;
    if (
      !body ||
      typeof body.slug !== "string" ||
      !/^[a-z0-9]+(?:-[a-z0-9]+)*$/.test(body.slug) ||
      !addr ||
      typeof addr.postal_code !== "string" ||
      !/^[0-9]{5}-?[0-9]{3}$/.test(addr.postal_code) ||
      typeof addr.number !== "string" ||
      !addr.number.trim() ||
      typeof addr.street !== "string" ||
      typeof addr.city !== "string" ||
      typeof addr.state !== "string" ||
      !/^[A-Za-z]{2}$/.test(addr.state) ||
      typeof subtotal !== "number" ||
      !Number.isInteger(subtotal) ||
      subtotal < 0 ||
      subtotal > 100_000_000
    ) {
      return json(400, { code: "MP-DELIVERY-400-PAYLOAD" }, headers);
    }
    const ctx = await rpc(service, "od_service_quote_context", { p_slug: body.slug });
    if (ctx.error) return json(statusForCode(ctx.error), { code: codeOf(ctx.error) }, headers);
    if (!ctx.data?.enabled) return json(200, { mode: "disabled" }, headers);
    // Depois do contexto: só loja real ocupa chave no limitador.
    const slugLimit = deps.quoteSlugLimiter.check(body.slug);
    if (!slugLimit.allowed) return rateLimited(slugLimit.retryAfterSeconds);

    // Loja sem zona ativa (zone_fee_cents nulo) só atende retirada: o pedido de entrega exige zona
    // (MP-ORDER-422-DELIVERY_ZONE), então nem cotação nem plano B por zona podem prometer entrega.
    if (ctx.data.zone_fee_cents === null) {
      return json(200, { mode: "pickup_only", reason: "no_zone" }, headers);
    }
    const fallback = ctx.data.fallback_mode === "pickup_only" ? "pickup_only" : "zone";
    const degrade = (reason: string) => json(200, { mode: fallback, reason }, headers);
    const od = ctx.data.has_credentials ? await odClient(service, ctx.data.restaurant_id) : null;
    if (!od) return degrade("not_configured");
    const { client, provider } = od;

    // Só estes campos vão à Freemobi, e o banco guarda o hash deles: o pedido precisa repetir o
    // mesmo endereço. Coordenada e complemento do cliente ficam de fora.
    const neighborhood = addr.neighborhood ?? addr.district;
    const quoted: Json = {
      postal_code: addr.postal_code,
      street: addr.street,
      number: addr.number,
      city: addr.city,
      state: addr.state,
      neighborhood: typeof neighborhood === "string" ? neighborhood : "",
    };

    try {
      const request = provider.buildAvailability({
        merchant: { id: ctx.data.restaurant_id, name: ctx.data.restaurant_name },
        profile: ctx.data.profile as Profile,
        deliveryAddress: quoted,
        subtotalCents: subtotal,
        onlinePayment: body.online_payment === true,
        now: now(),
      });
      const res = await client.availability(request);
      const parsed = provider.parseAvailability(res.data);
      await health(service, ctx.data.restaurant_id, provider, true);
      if (!parsed) return degrade("no_vehicle");
      const stored = await rpc(service, "od_service_store_quote", {
        p_restaurant_id: ctx.data.restaurant_id,
        p_address: quoted,
        p_fee_cents: parsed.feeCents,
        p_eta_minutes: parsed.etaMinutes,
        p_vehicle: parsed.vehicle,
        p_ttl_seconds: ctx.data.quote_ttl_seconds,
      });
      if (stored.error) return degrade("store_failed");
      return json(200, { mode: "quote", ...stored.data }, headers);
    } catch (e) {
      log({ at: "quote", reason: e instanceof OdError ? e.kind : "error" });
      await health(
        service,
        ctx.data.restaurant_id,
        provider,
        false,
        e instanceof OdError ? e.kind.toUpperCase() : "ERROR",
      );
      return degrade(e instanceof OdError ? e.kind : "error");
    }
  }

  // ---- Rastreio público ---------------------------------------------------
  async function tracking(token: string, headers: Record<string, string>): Promise<Response> {
    const service = deps.service();
    if (!service) return json(503, { code: "MP-DELIVERY-503-UNAVAILABLE" }, headers);
    const r = await rpc(service, "mobipedidos_track_delivery", { p_tracking_token: token });
    if (r.error) return json(statusForCode(r.error), { code: codeOf(r.error) }, headers);
    return json(200, r.data, headers);
  }

  // ---- Webhooks -----------------------------------------------------------
  async function verifiedWebhook(
    req: Request,
    pathMerchantId: string | null = null,
  ): Promise<
    | {
        ok: true;
        restaurantId: string;
        raw: string;
        secret: string | null;
        provider: LogisticsProvider;
      }
    | { ok: false; res: Response }
  > {
    const service = deps.service();
    if (!service) return { ok: false, res: problem(503, "MP-DELIVERY-503-UNAVAILABLE") };
    const merchantId = req.headers.get("x-app-merchantid") ?? pathMerchantId;
    const signature = req.headers.get("x-app-signature");
    // Token do gatilho: header x-webhook-token é o caminho preferido. A query (?token=) é legado, só para
    // provedor que não consegue mandar header, e a URL nunca é registrada em log.
    const headerToken = req.headers.get("x-webhook-token");
    const queryToken = new URL(req.url).searchParams.get("token");
    const token = headerToken ?? queryToken;
    const raw = await req.text();
    if (raw.length > 262_144) return { ok: false, res: problem(400, "MP-DELIVERY-400-PAYLOAD") };
    if (!merchantId || (!signature && !token))
      return { ok: false, res: problem(403, "MP-DELIVERY-403-SIGNATURE") };
    const store = await rpc(service, "od_service_restaurant_for_webhook", {
      p_merchant_id: merchantId,
    });
    // Loja desconhecida e assinatura errada respondem igual: não revela quais lojas existem.
    if (store.error || !store.data?.found) {
      return { ok: false, res: problem(403, "MP-DELIVERY-403-SIGNATURE") };
    }
    const provider = providerFor(store.data.provider);
    const secret = typeof store.data.client_secret === "string" ? store.data.client_secret : null;
    let authenticated = false;
    if (signature && secret) authenticated = await verifySignature(secret, raw, signature);
    // Token da loja: só para provedor que admite (a Foody não documenta assinatura nos hooks). Vale o atual e,
    // durante a janela de rotação, o anterior. Query só quando o provedor não manda header.
    const presented = headerToken ?? (provider.webhookTokenInQuery ? queryToken : null);
    if (!authenticated && provider.webhookTokenAllowed && presented) {
      for (const valid of [store.data.webhook_token, store.data.webhook_token_prev]) {
        if (typeof valid === "string" && valid.length >= 16 && constantTimeEqual(valid, presented))
          authenticated = true;
      }
    }
    if (!authenticated) {
      log({ at: "webhook", reason: "bad_signature", restaurant_id: store.data.restaurant_id });
      return { ok: false, res: problem(403, "MP-DELIVERY-403-SIGNATURE") };
    }
    return { ok: true, restaurantId: store.data.restaurant_id, raw, secret, provider };
  }

  async function deliveryUpdate(req: Request, pathMerchantId: string | null): Promise<Response> {
    const v = await verifiedWebhook(req, pathMerchantId);
    if (!v.ok) return v.res;
    // Provedor que desativa o gatilho após erros seguidos (Foody): payload autenticado que não é
    // evento nosso (teste do gatilho, pedido de outro sistema) responde 200 e é ignorado.
    const ignore = (reason: string) =>
      v.provider.webhookAlways200
        ? json(200, { ignored: reason })
        : problem(400, "MP-DELIVERY-400-PAYLOAD");
    let evt: Json;
    try {
      evt = JSON.parse(v.raw) as Json;
    } catch {
      return ignore("payload");
    }
    const type = (evt.event as Json | undefined)?.type;
    if (!isDeliveryEvent(type) || !isUuid(evt.orderId)) return ignore("not_a_delivery_event");
    const service = deps.service()!;
    const key = await eventDedupeKey(evt);
    const applied = await rpc(service, "od_service_apply_event", {
      p_restaurant_id: v.restaurantId,
      p_dedupe_key: key,
      p_event: evt,
    });
    if (applied.error) {
      const status = statusForCode(applied.error);
      if (v.provider.webhookAlways200 && status < 500) return json(200, { ignored: "not_applied" });
      return problem(status >= 500 ? 503 : status, codeOf(applied.error));
    }
    // A spec pede 200 com corpo vazio como confirmação.
    return new Response(null, { status: 200 });
  }

  async function confirmationCode(req: Request): Promise<Response> {
    const v = await verifiedWebhook(req);
    if (!v.ok) return v.res;
    let body: Json;
    try {
      body = JSON.parse(v.raw) as Json;
    } catch {
      return problem(400, "MP-DELIVERY-400-PAYLOAD");
    }
    if (!isUuid(body.orderId) || typeof body.deliveryCode !== "string")
      return problem(400, "MP-DELIVERY-400-PAYLOAD");
    const service = deps.service()!;
    const note = await rpc(service, "od_service_note_confirmation_code", {
      p_restaurant_id: v.restaurantId,
      p_order_id: body.orderId,
    });
    if (note.error)
      return problem(statusForCode(note.error), "MP-DELIVERY-404-ORDER", "Pedido não encontrado");
    if (!note.data?.confirmation_code_required)
      return problem(400, "MP-DELIVERY-400-CODE", "Esta entrega não usa código de confirmação");
    if (!v.secret) return problem(403, "MP-DELIVERY-403-SIGNATURE");
    const expected = await expectedConfirmationCode(v.secret, body.orderId);
    if (body.deliveryCode !== expected)
      return problem(400, "MP-DELIVERY-400-CODE", "Código de confirmação inválido");
    return json(200, { orderId: body.orderId, deliveryCode: body.deliveryCode });
  }

  // ---- Envio da corrida (pós-commit) -------------------------------------
  async function sendAttempt(
    service: RpcClient,
    dispatchId: string,
  ): Promise<{ state: string; error?: string }> {
    const prep = await rpc(service, "od_service_prepare_attempt", { p_dispatch_id: dispatchId });
    if (prep.error) return { state: "error", error: codeOf(prep.error) };
    if (prep.data?.skip) return { state: String(prep.data.state) };
    const ctx = prep.data as unknown as AttemptContext;
    const fail = async (code: string) => {
      await rpc(service, "od_service_record_failure", {
        p_dispatch_id: dispatchId,
        p_error_code: code,
      });
      return { state: "request_failed", error: code };
    };
    const od = await odClient(service, ctx.restaurant_id);
    if (!od) return fail("NO_CREDENTIALS_OR_BASE_URL");
    try {
      const res = await od.client.newDelivery(od.provider.buildDelivery(ctx));
      const d = res.data as {
        deliveryId?: unknown;
        event?: unknown;
        completion?: { rejectAfter?: unknown };
      } | null;
      if (!d || typeof d.deliveryId !== "string") {
        await health(service, ctx.restaurant_id, od.provider, false, "BAD_RESPONSE");
        return fail("BAD_RESPONSE");
      }
      await health(service, ctx.restaurant_id, od.provider, true);
      await rpc(service, "od_service_record_sent", {
        p_dispatch_id: dispatchId,
        p_external_delivery_id: d.deliveryId,
        p_event: typeof d.event === "string" ? d.event : "PENDING",
        p_reject_after:
          typeof d.completion?.rejectAfter === "string" ? d.completion.rejectAfter : null,
        p_confirmation_code_required: false,
      });
      return { state: "pending" };
    } catch (e) {
      const kind = e instanceof OdError ? e.kind : "error";
      log({ at: "send", kind, status: e instanceof OdError ? e.status : 0 });
      await health(service, ctx.restaurant_id, od.provider, false, kind.toUpperCase());
      return fail(
        kind === "unavailable"
          ? "UNAVAILABLE"
          : kind === "auth"
            ? "AUTH"
            : kind === "rejected"
              ? "REJECTED_422"
              : "INVALID_REQUEST",
      );
    }
  }

  async function cancelAttempt(
    service: RpcClient,
    dispatchId: string,
    reason: string,
  ): Promise<{ ok: boolean; error?: string }> {
    const info = await rpc(service, "od_service_get_dispatch", { p_dispatch_id: dispatchId });
    if (info.error) return { ok: false, error: codeOf(info.error) };
    const od = await odClient(service, info.data.restaurant_id);
    if (!od) return { ok: false, error: "NO_CREDENTIALS_OR_BASE_URL" };
    try {
      const res = await od.client.cancel(info.data.order_id, {
        reason,
        action:
          info.data.state === "in_progress" || info.data.state === "cancel_requested"
            ? "RETURN_TO_STORE"
            : "CANCEL_DELIVERY",
      });
      const charges =
        (res.data as { additionalCharges?: unknown } | null)?.additionalCharges === true;
      await rpc(service, "od_service_record_cancel", {
        p_dispatch_id: dispatchId,
        p_ok: true,
        p_additional_charges: charges,
      });
      return { ok: true };
    } catch (e) {
      await rpc(service, "od_service_record_cancel", {
        p_dispatch_id: dispatchId,
        p_ok: false,
        p_additional_charges: false,
      });
      return { ok: false, error: e instanceof OdError ? e.kind : "error" };
    }
  }

  async function sendReady(
    service: RpcClient,
    dispatchId: string,
  ): Promise<{ ok: boolean; error?: string }> {
    const info = await rpc(service, "od_service_get_dispatch", { p_dispatch_id: dispatchId });
    if (info.error) return { ok: false, error: codeOf(info.error) };
    const od = await odClient(service, info.data.restaurant_id);
    if (!od) return { ok: false, error: "NO_CREDENTIALS_OR_BASE_URL" };
    try {
      await od.client.readyForPickup(info.data.order_id);
      await rpc(service, "od_service_record_ready", { p_dispatch_id: dispatchId });
      return { ok: true };
    } catch (e) {
      return { ok: false, error: e instanceof OdError ? e.kind : "error" };
    }
  }

  // ---- Rotas de usuário (JWT) --------------------------------------------
  async function userRoute(
    path: string,
    req: Request,
    headers: Record<string, string>,
  ): Promise<Response> {
    const authz = req.headers.get("authorization");
    if (!authz || !/^Bearer\s+\S+$/i.test(authz))
      return json(401, { code: "MP-DELIVERY-401-AUTH" }, headers);
    const user = deps.user(authz);
    const service = deps.service();
    if (!user || !service) return json(503, { code: "MP-DELIVERY-503-UNAVAILABLE" }, headers);
    const body = (await req.json().catch(() => null)) as Json | null;
    if (!body) return json(400, { code: "MP-DELIVERY-400-PAYLOAD" }, headers);

    if (path === "/webhook-token/rotate") {
      if (
        !isUuid(body.restaurant_id) ||
        !isProviderId(body.provider) ||
        !usesWebhookToken(providerFor(body.provider))
      )
        return json(400, { code: "MP-DELIVERY-400-PAYLOAD" }, headers);
      const authorized = await rpc(user, "mobipedidos_od_authorize_credentials", {
        p_restaurant_id: body.restaurant_id,
      });
      if (authorized.error)
        return json(statusForCode(authorized.error), { code: codeOf(authorized.error) }, headers);
      const rotated = await rpc(service, "od_service_rotate_webhook_token", {
        p_restaurant_id: body.restaurant_id,
        p_provider: body.provider,
        p_new_token: randomToken(),
        p_grace_seconds:
          typeof body.grace_seconds === "number" && Number.isInteger(body.grace_seconds)
            ? body.grace_seconds
            : 86_400,
      });
      if (rotated.error || typeof rotated.data?.webhook_token !== "string")
        return json(
          rotated.error ? statusForCode(rotated.error) : 500,
          { code: rotated.error ? codeOf(rotated.error) : "MP-DELIVERY-500-INTERNAL" },
          headers,
        );
      // Só o token novo e o fim da janela do anterior voltam; o dono atualiza o gatilho do parceiro.
      return json(
        200,
        {
          provider: body.provider,
          webhook_token: rotated.data.webhook_token,
          previous_valid_until: rotated.data.previous_valid_until ?? null,
        },
        headers,
      );
    }

    if (path === "/credentials") {
      if (
        !isUuid(body.restaurant_id) ||
        typeof body.client_id !== "string" ||
        typeof body.client_secret !== "string" ||
        body.client_id.length < 3 ||
        body.client_id.length > 200 ||
        body.client_secret.length < 8 ||
        body.client_secret.length > 512
      ) {
        return json(400, { code: "MP-DELIVERY-400-PAYLOAD" }, headers);
      }
      if (body.provider !== undefined && !isProviderId(body.provider))
        return json(400, { code: "MP-DELIVERY-400-PAYLOAD" }, headers);
      const ok = await rpc(user, "mobipedidos_od_authorize_credentials", {
        p_restaurant_id: body.restaurant_id,
      });
      if (ok.error) return json(statusForCode(ok.error), { code: codeOf(ok.error) }, headers);
      if (isProviderId(body.provider) && usesWebhookToken(providerFor(body.provider))) {
        // Foody e demais parceiros: credencial Open Delivery do painel do parceiro + token do gatilho da loja.
        const foodyPut = await rpc(service, "od_service_put_provider_credentials", {
          p_restaurant_id: body.restaurant_id,
          p_provider: body.provider,
          p_client_id: body.client_id,
          p_client_secret: body.client_secret,
          p_webhook_token: randomToken(),
        });
        if (foodyPut.error || typeof foodyPut.data?.webhook_token !== "string")
          return json(500, { code: "MP-DELIVERY-500-INTERNAL" }, headers);
        // Só o token do gatilho volta (o dono o cola na URL do gatilho, ?token=). O segredo nunca volta.
        return json(
          200,
          {
            has_credentials: true,
            provider: body.provider,
            webhook_token: foodyPut.data.webhook_token,
          },
          headers,
        );
      }
      const put = await rpc(service, "od_service_put_credentials", {
        p_restaurant_id: body.restaurant_id,
        p_client_id: body.client_id,
        p_client_secret: body.client_secret,
      });
      if (put.error) {
        const taken = codeOf(put.error) === "MP-DELIVERY-409-CLIENT_ID_TAKEN";
        return json(
          taken ? 409 : 500,
          { code: taken ? "MP-DELIVERY-409-CLIENT_ID_TAKEN" : "MP-DELIVERY-500-INTERNAL" },
          headers,
        );
      }
      return json(200, { has_credentials: true }, headers); // nunca ecoa o segredo
    }

    if (!isUuid(body.order_id)) return json(400, { code: "MP-DELIVERY-400-PAYLOAD" }, headers);

    if (path === "/dispatch") {
      if (typeof body.idempotency_key !== "string")
        return json(400, { code: "MP-DELIVERY-400-PAYLOAD" }, headers);
      const r = await rpc(user, "mobipedidos_od_request_dispatch", {
        p_order_id: body.order_id,
        p_idempotency_key: body.idempotency_key,
      });
      if (r.error) return json(statusForCode(r.error), { code: codeOf(r.error) }, headers);
      // Pós-commit: o pedido de motoboy já está gravado; falha de envio vira request_failed, não perde o pedido.
      const sent: { state: string; error?: string } =
        r.data.state === "requested"
          ? await sendAttempt(service, r.data.dispatch_id)
          : { state: r.data.state };
      return json(
        200,
        {
          dispatch_id: r.data.dispatch_id,
          attempt_no: r.data.attempt_no,
          state: sent.state,
          error: sent.error ?? null,
        },
        headers,
      );
    }

    if (path === "/cancel") {
      const reason = typeof body.reason === "string" ? body.reason : "OTHER";
      const r = await rpc(user, "mobipedidos_od_request_cancel", {
        p_order_id: body.order_id,
        p_reason: reason,
      });
      if (r.error) return json(statusForCode(r.error), { code: codeOf(r.error) }, headers);
      if (r.data.state === "cancel_requested") {
        const c = await cancelAttempt(service, r.data.dispatch_id, reason);
        return json(
          200,
          {
            dispatch_id: r.data.dispatch_id,
            state: c.ok ? "cancel_requested" : "accepted",
            error: c.error ?? null,
          },
          headers,
        );
      }
      return json(
        200,
        { dispatch_id: r.data.dispatch_id, state: r.data.state, error: null },
        headers,
      );
    }

    const action =
      path === "/ready"
        ? "ready_for_pickup"
        : path === "/problem"
          ? "handle_problem"
          : path === "/status"
            ? "status"
            : null;
    if (!action) return json(404, { code: "MP-DELIVERY-404-ROUTE" }, headers);
    const auth = await rpc(user, "mobipedidos_od_authorize_action", {
      p_order_id: body.order_id,
      p_action: action,
    });
    if (auth.error) return json(statusForCode(auth.error), { code: codeOf(auth.error) }, headers);
    const od = await odClient(service, auth.data.restaurant_id);
    if (!od) return json(503, { code: "MP-DELIVERY-503-UNAVAILABLE" }, headers);
    const client = od.client;
    try {
      if (action === "ready_for_pickup") {
        await client.readyForPickup(body.order_id);
        await rpc(service, "od_service_record_ready", { p_dispatch_id: auth.data.dispatch_id });
        return json(200, { ok: true }, headers);
      }
      if (action === "handle_problem") {
        const reason = typeof body.reason === "string" ? body.reason : "OTHER";
        const act = typeof body.action === "string" ? body.action : "";
        if (!["RETURN_TO_STORE", "DELIVER_PRODUCT", "CANCEL_DELIVERY"].includes(act))
          return json(400, { code: "MP-DELIVERY-400-PAYLOAD" }, headers);
        await client.handleProblem(body.order_id, {
          reason,
          action: act,
          ...(typeof body.message === "string" ? { message: body.message.slice(0, 300) } : {}),
        });
        await rpc(service, "od_service_record_problem_handled", {
          p_dispatch_id: auth.data.dispatch_id,
        });
        return json(200, { ok: true }, headers);
      }
      // status: reconcilia eventos perdidos lendo GET /logistics/delivery/{orderId}; a dedupe evita duplicar.
      const res = await client.details(body.order_id);
      const d = res.data as { deliveryId?: unknown; events?: Json[] } | null;
      let applied = 0;
      for (const e of Array.isArray(d?.events) ? d!.events! : []) {
        const evt = { deliveryId: d?.deliveryId, orderId: body.order_id, event: e } as Json;
        if (!isDeliveryEvent(e.type)) continue;
        const r = await rpc(service, "od_service_apply_event", {
          p_restaurant_id: auth.data.restaurant_id,
          p_dedupe_key: await eventDedupeKey(evt),
          p_event: evt,
        });
        if (!r.error && r.data?.applied) applied += 1;
      }
      return json(200, { ok: true, applied }, headers);
    } catch (e) {
      const kind = e instanceof OdError ? e.kind : "error";
      return json(
        kind === "unavailable" ? 503 : 502,
        { code: "MP-DELIVERY-502-UPSTREAM", kind },
        headers,
      );
    }
  }

  // ---- Worker -------------------------------------------------------------
  async function sweep(req: Request): Promise<Response> {
    const secret = req.headers.get("x-sweep-secret");
    if (!deps.sweepSecret || !secret || !sameSecret(secret, deps.sweepSecret))
      return json(403, { code: "MP-DELIVERY-403-FORBIDDEN" });
    const service = deps.service();
    if (!service) return json(503, { code: "MP-DELIVERY-503-UNAVAILABLE" });
    // A limpeza do telefone roda mesmo se a fila falhar.
    let purged: unknown = null;
    const purge = async () => {
      const r = await rpc(service, "od_service_purge_contacts", {}).catch(() => null);
      purged = r && !r.error ? r.data : null;
    };
    const list = await rpc(service, "od_service_pending_attempts", { p_limit: 25 });
    if (list.error) {
      await purge();
      return json(500, { code: "MP-DELIVERY-500-INTERNAL" });
    }
    const done: Json[] = [];
    try {
      for (const row of (list.data ?? []) as unknown as Array<{
        dispatch_id: string;
        kind: string;
      }>) {
        if (row.kind === "send")
          done.push({
            id: row.dispatch_id,
            kind: row.kind,
            ...(await sendAttempt(service, row.dispatch_id)),
          });
        // Reenviar um POST que pode ter chegado duplicaria a corrida: expira como falha e o operador decide.
        else if (row.kind === "timeout") {
          await rpc(service, "od_service_record_failure", {
            p_dispatch_id: row.dispatch_id,
            p_error_code: "SENDING_TIMEOUT",
          });
          done.push({ id: row.dispatch_id, kind: row.kind });
        } else if (row.kind === "cancel")
          done.push({
            id: row.dispatch_id,
            kind: row.kind,
            ...(await cancelAttempt(service, row.dispatch_id, "OTHER")),
          });
        else if (row.kind === "ready")
          done.push({
            id: row.dispatch_id,
            kind: row.kind,
            ...(await sendReady(service, row.dispatch_id)),
          });
      }
    } finally {
      await purge();
    }
    return json(200, {
      processed: done.length,
      items: done,
      purged_contacts: purged,
    });
  }

  return async function handle(req: Request): Promise<Response> {
    const headers = cors(req);
    if (req.method === "OPTIONS") return new Response(null, { status: 204, headers });
    if (!deps.enabled) return json(503, { code: "MP-DELIVERY-503-DISABLED" }, headers);
    const url = new URL(req.url);
    const i = url.pathname.indexOf("/pedidos-logistics");
    const path =
      (i >= 0 ? url.pathname.slice(i + "/pedidos-logistics".length) : url.pathname).replace(
        /\/+$/,
        "",
      ) || "/";

    try {
      const hook = /^\/deliveryUpdate(?:\/([0-9a-f-]{36}))?$/i.exec(path);
      if (req.method === "POST" && hook) return await deliveryUpdate(req, hook[1] ?? null);
      if (req.method === "POST" && path === "/logistics/confirmationCode")
        return await confirmationCode(req);
      if (req.method === "POST" && path === "/sweep") return await sweep(req);
      if (req.method === "POST" && path === "/quote") return await quote(req, headers);
      if (req.method === "GET" && path.startsWith("/tracking/"))
        return await tracking(path.slice("/tracking/".length), headers);
      if (
        (req.method === "POST" &&
          ["/dispatch", "/cancel", "/ready", "/problem", "/status"].includes(path)) ||
        (req.method === "PUT" && path === "/credentials") ||
        (req.method === "POST" && path === "/webhook-token/rotate")
      )
        return await userRoute(path, req, headers);
      return json(404, { code: "MP-DELIVERY-404-ROUTE" }, headers);
    } catch (e) {
      log({ at: "handler", error: e instanceof Error ? e.name : "unknown" });
      return json(500, { code: "MP-DELIVERY-500-INTERNAL" }, headers);
    }
  };
}
