// API Cardápio para parceiros: lojas, cardápio publicado, pedidos e logística de entrega.
//
// Esta camada só autentica, recorta, valida o formato e traduz. Preço, frete, horário, status e
// transição ficam no MobiPedidos (mobipedidos_create_order e mobipedidos_apply_order_transition);
// a logística reaproveita a Edge pedidos-logistics (cotação, despacho, cancelamento, "pronto",
// problema, deliveryUpdate e confirmationCode) sem copiar a regra dela. O parceiro só alcança as
// lojas vinculadas a ele (private.eva_api_cd_stores). O token só existe aqui em memória.

import { readBodyLimited, sha256Hex } from "../yatta-api-token/core.ts";

const MAX_BODY_BYTES = 65_536;
const DEFAULT_LIMIT = 50;
const MAX_LIMIT = 200;
const TOKEN_PATTERN = /^yat_at_[0-9a-f]{64}$/;
const UUID_PATTERN = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const IDEMPOTENCY_PATTERN = /^[A-Za-z0-9._:-]{16,200}$/;
const CURSOR_PATTERN = /^[0-9]{1,18}$/;

const SCOPES = {
  storesRead: "cardapio.stores.read",
  storesWrite: "cardapio.stores.write",
  ordersRead: "cardapio.orders.read",
  ordersWrite: "cardapio.orders.write",
  deliveryWrite: "cardapio.delivery.write",
} as const;

const ORDER_TYPES = ["pickup", "delivery"] as const;
const PAYMENT_METHODS = ["cash", "pix", "credit_card", "debit_card"] as const;
const COMMANDS = ["confirm", "start_preparing", "mark_ready", "dispatch", "complete", "cancel"];
const EXPECTED_STATUSES = ["new", "confirmed", "preparing", "ready", "out_for_delivery"];
const AUTO_STATUSES = ["confirmed", "preparing", "ready"];
const PROBLEM_ACTIONS = ["RETURN_TO_STORE", "DELIVER_PRODUCT", "CANCEL_DELIVERY"];

/** Catálogo mantido pela Yatta. A loja escolhe por id; a URL do operador vem do ambiente. */
export const LOGISTICS_OPERATORS = [
  { id: "freemobi", name: "Freemobi", protocol: "open-delivery-1.7.1" },
] as const;

export type ApiEnvironment = "sandbox" | "production";

export type IntrospectResult =
  | { active: false }
  | {
      active: true;
      api_client_id: string;
      empresa_id: string;
      environment: ApiEnvironment;
      scopes: string[];
    };

/** Recorte da credencial. Vem sempre do token, nunca da requisição. */
export type CredentialScope = { apiClientId: string; empresaId: string };

/** Chamada à Edge pedidos-logistics (em processo). `scope` só vai nas rotas de parceiro. */
export type LogisticsCall = {
  method: "GET" | "POST" | "PUT";
  path: string;
  body?: string;
  headers?: Record<string, string>;
  scope?: CredentialScope;
};

export type CardapioDeps = {
  enabled: boolean;
  environment: ApiEnvironment;
  introspect: (tokenHash: string) => Promise<IntrospectResult>;
  /** Chama uma RPC eva_api_cd_*; devolve o jsonb cru. */
  rpc: (name: string, args: Record<string, unknown>) => Promise<unknown>;
  logistics: (call: LogisticsCall) => Promise<Response>;
  allow: (key: string, bucket: "default" | "webhook") => boolean;
  now?: () => Date;
  log: (event: Record<string, unknown>) => void;
};

type FieldError = { field: string; message: string };
type Json = Record<string, unknown>;
type RpcResult = { ok?: boolean; data?: unknown; replayed?: boolean; error?: string; mp?: string };

type Op =
  | "listStores"
  | "getStore"
  | "getStoreRuntime"
  | "getPublishedMenu"
  | "updateItemAvailability"
  | "createOrder"
  | "listOrderEvents"
  | "getOrder"
  | "transitionOrder"
  | "quoteDelivery"
  | "dispatchDelivery"
  | "cancelDelivery"
  | "notifyDeliveryReady"
  | "reportDeliveryProblem"
  | "getDeliveryStatus"
  | "getDeliveryTracking"
  | "listLogisticsOperators"
  | "getStoreLogistics"
  | "setStoreLogistics"
  | "receiveDeliveryUpdate"
  | "receiveDeliveryConfirmationCode";

type Route = { op: Op; scope: string | null; storeId?: string; orderId?: string; itemId?: string };
type RouteMatch = { route: Route } | { allow: string } | null;

const REFUSALS: Record<string, { status: number; code: string; title: string }> = {
  store_not_found: { status: 404, code: "CD-STORE-404-NOT-FOUND", title: "Loja não encontrada" },
  order_not_found: { status: 404, code: "CD-ORDER-404-NOT-FOUND", title: "Pedido não encontrado" },
  item_not_found: { status: 404, code: "CD-ITEM-404-NOT-FOUND", title: "Item não encontrado" },
  delivery_not_found: {
    status: 404,
    code: "CD-DELIVERY-404-NOT-FOUND",
    title: "Este pedido não tem entrega",
  },
  idempotency_conflict: {
    status: 409,
    code: "CD-IDEMPOTENCY-409-BODY-MISMATCH",
    title: "Chave de idempotência usada em outra operação",
  },
  version_conflict: {
    status: 409,
    code: "CD-ORDER-409-VERSION-CONFLICT",
    title: "O pedido mudou: confira expectedStatus e expectedVersion",
  },
  operator_unknown: {
    status: 422,
    code: "CD-LOGISTICS-422-OPERATOR-UNKNOWN",
    title: "Operador logístico fora do catálogo",
  },
  profile_incomplete: {
    status: 422,
    code: "CD-LOGISTICS-422-PROFILE-INCOMPLETE",
    title: "Complete o endereço de coleta da loja antes de ligar a logística",
  },
  auto_status_invalid: {
    status: 400,
    code: "CD-REQUEST-400-INVALID",
    title: "autoDispatchStatus inválido",
  },
};

function isObject(value: unknown): value is Json {
  return typeof value === "object" && value !== null && !Array.isArray(value);
}

function parseJsonObject(raw: string): Json | null {
  try {
    const value: unknown = JSON.parse(raw);
    return isObject(value) ? value : null;
  } catch {
    return null;
  }
}

function isUuid(value: unknown): value is string {
  return typeof value === "string" && UUID_PATTERN.test(value);
}

function matchRoute(method: string, pathname: string): RouteMatch {
  const path = /\/cardapio(\/.*)$/.exec(pathname)?.[1]?.replace(/\/+$/, "");
  if (!path) return null;
  const R = (route: Route): RouteMatch => ({ route });

  if (path === "/stores") {
    return method === "GET" ? R({ op: "listStores", scope: SCOPES.storesRead }) : { allow: "GET" };
  }
  if (path === "/logistics/operators") {
    return method === "GET"
      ? R({ op: "listLogisticsOperators", scope: SCOPES.storesRead })
      : { allow: "GET" };
  }
  if (path === "/logistics/deliveryUpdate" || path === "/logistics/confirmationCode") {
    const op = path.endsWith("Update")
      ? "receiveDeliveryUpdate"
      : "receiveDeliveryConfirmationCode";
    return method === "POST" ? R({ op, scope: null }) : { allow: "POST" };
  }

  const store = /^\/stores\/([^/]+)(?:\/(.+))?$/.exec(path);
  if (store) {
    const storeId = store[1];
    const rest = store[2] ?? "";
    if (!UUID_PATTERN.test(storeId)) return null;
    const simple = (
      methods: Record<string, [Op, string]>,
      extra: Partial<Route> = {},
    ): RouteMatch => {
      const hit = methods[method];
      if (hit) return R({ op: hit[0], scope: hit[1], storeId, ...extra });
      return { allow: Object.keys(methods).join(", ") };
    };
    if (rest === "") return simple({ GET: ["getStore", SCOPES.storesRead] });
    if (rest === "runtime") return simple({ GET: ["getStoreRuntime", SCOPES.storesRead] });
    if (rest === "menu") return simple({ GET: ["getPublishedMenu", SCOPES.storesRead] });
    if (rest === "orders") return simple({ POST: ["createOrder", SCOPES.ordersWrite] });
    if (rest === "order-events") return simple({ GET: ["listOrderEvents", SCOPES.ordersRead] });
    if (rest === "delivery/quote") {
      return simple({ POST: ["quoteDelivery", SCOPES.deliveryWrite] });
    }
    if (rest === "logistics") {
      return simple({
        GET: ["getStoreLogistics", SCOPES.storesRead],
        PUT: ["setStoreLogistics", SCOPES.storesWrite],
      });
    }
    const item = /^items\/([^/]+)\/availability$/.exec(rest);
    if (item) {
      if (!UUID_PATTERN.test(item[1])) return null;
      return simple({ PATCH: ["updateItemAvailability", SCOPES.storesWrite] }, { itemId: item[1] });
    }
    return null;
  }

  const order = /^\/orders\/([^/]+)(?:\/(.+))?$/.exec(path);
  if (order) {
    const orderId = order[1];
    const rest = order[2] ?? "";
    if (!UUID_PATTERN.test(orderId)) return null;
    const simple = (methods: Record<string, [Op, string]>): RouteMatch => {
      const hit = methods[method];
      if (hit) return R({ op: hit[0], scope: hit[1], orderId });
      return { allow: Object.keys(methods).join(", ") };
    };
    if (rest === "") return simple({ GET: ["getOrder", SCOPES.ordersRead] });
    if (rest === "transitions") return simple({ POST: ["transitionOrder", SCOPES.ordersWrite] });
    if (rest === "delivery") return simple({ GET: ["getDeliveryStatus", SCOPES.ordersRead] });
    if (rest === "delivery/tracking") {
      return simple({ GET: ["getDeliveryTracking", SCOPES.ordersRead] });
    }
    if (rest === "delivery/dispatch") {
      return simple({ POST: ["dispatchDelivery", SCOPES.deliveryWrite] });
    }
    if (rest === "delivery/cancel")
      return simple({ POST: ["cancelDelivery", SCOPES.deliveryWrite] });
    if (rest === "delivery/ready") {
      return simple({ POST: ["notifyDeliveryReady", SCOPES.deliveryWrite] });
    }
    if (rest === "delivery/problem") {
      return simple({ POST: ["reportDeliveryProblem", SCOPES.deliveryWrite] });
    }
  }
  return null;
}

function validateAddress(value: unknown, prefix: string, errors: FieldError[]): Json | null {
  if (!isObject(value)) {
    errors.push({ field: prefix, message: "Informe o endereço." });
    return null;
  }
  const add = (field: string, message: string) =>
    errors.push({ field: `${prefix}.${field}`, message });
  const text = (field: string, required: boolean) => {
    const raw = value[field];
    if (raw === undefined || raw === null) {
      if (required) add(field, "Obrigatório.");
      return null;
    }
    if (typeof raw !== "string" || (required && !raw.trim()) || raw.length > 160) {
      add(field, "Texto de 1 a 160 caracteres.");
      return null;
    }
    return raw.trim() || null;
  };
  const postal = value.postalCode;
  if (typeof postal !== "string" || !/^[0-9]{5}-?[0-9]{3}$/.test(postal)) {
    add("postalCode", "CEP com 8 dígitos.");
  }
  const state = value.state;
  if (typeof state !== "string" || !/^[A-Za-z]{2}$/.test(state)) add("state", "UF com 2 letras.");
  const out = {
    postal_code: typeof postal === "string" ? postal.replace("-", "") : "",
    street: text("street", true),
    number: text("number", true),
    complement: text("complement", false),
    neighborhood: text("neighborhood", true),
    city: text("city", true),
    state: typeof state === "string" ? state.toUpperCase() : "",
  };
  return out;
}

/** Lista fechada: preço, total, taxa e desconto no corpo nunca chegam ao banco. */
function buildOrderPayload(body: Json): { payload: Json; errors: FieldError[] } {
  const errors: FieldError[] = [];
  const add = (field: string, message: string) => errors.push({ field, message });
  const orderType = body.orderType;
  if (!ORDER_TYPES.includes(orderType as never)) add("orderType", "Use pickup ou delivery.");
  if (!PAYMENT_METHODS.includes(body.paymentMethod as never)) {
    add("paymentMethod", "Use cash, pix, credit_card ou debit_card.");
  }
  if (!isUuid(body.menuVersionId))
    add("menuVersionId", "Informe o menuVersionId do cardápio publicado.");
  const consumer = body.consumer;
  let consumerOut: Json = {};
  if (!isObject(consumer)) {
    add("consumer", "Informe nome e telefone do consumidor.");
  } else {
    const name = consumer.name;
    const phone = consumer.phone;
    if (typeof name !== "string" || !name.trim() || name.length > 160) {
      add("consumer.name", "Nome de 1 a 160 caracteres.");
    }
    if (
      typeof phone !== "string" ||
      phone.length > 32 ||
      !/^[0-9 ()+.-]+$/.test(phone) ||
      phone.replace(/\D/g, "").length < 8 ||
      phone.replace(/\D/g, "").length > 20
    ) {
      add("consumer.phone", "Telefone com 8 a 20 dígitos.");
    }
    consumerOut = { name: typeof name === "string" ? name.trim() : "", phone };
  }
  const notes = body.notes;
  if (notes !== undefined && notes !== null && (typeof notes !== "string" || notes.length > 500)) {
    add("notes", "Até 500 caracteres.");
  }
  const items: Json[] = [];
  if (!Array.isArray(body.items) || body.items.length < 1 || body.items.length > 50) {
    add("items", "Envie de 1 a 50 itens.");
  } else {
    body.items.forEach((raw, index) => {
      const at = `items[${index}]`;
      if (!isObject(raw) || !isUuid(raw.productId))
        return add(`${at}.productId`, "Informe o productId.");
      const quantity = raw.quantity;
      if (!Number.isInteger(quantity) || (quantity as number) < 1 || (quantity as number) > 99) {
        add(`${at}.quantity`, "Quantidade de 1 a 99.");
      }
      if (raw.notes != null && (typeof raw.notes !== "string" || raw.notes.length > 500)) {
        add(`${at}.notes`, "Até 500 caracteres.");
      }
      const modifiers: Json[] = [];
      if (raw.modifiers != null) {
        if (!Array.isArray(raw.modifiers) || raw.modifiers.length > 50) {
          add(`${at}.modifiers`, "Até 50 complementos.");
        } else {
          for (const m of raw.modifiers) {
            if (!isObject(m) || !isUuid(m.modifierOptionId)) {
              add(`${at}.modifiers`, "Informe o modifierOptionId.");
              break;
            }
            modifiers.push({ modifier_option_id: m.modifierOptionId });
          }
        }
      }
      items.push({
        product_id: raw.productId,
        quantity,
        ...(typeof raw.notes === "string" ? { notes: raw.notes } : {}),
        modifiers,
      });
    });
  }
  const payload: Json = {
    order_type: orderType,
    payment_method: body.paymentMethod,
    menu_version_id: body.menuVersionId,
    consumer: consumerOut,
    items,
    ...(typeof notes === "string" ? { notes } : {}),
  };
  if (orderType === "delivery") {
    const delivery = body.delivery;
    if (!isObject(delivery) || !isUuid(delivery.zoneId)) {
      add("delivery", "Entrega exige zoneId e endereço.");
    } else {
      const address = validateAddress(delivery.address, "delivery.address", errors);
      payload.delivery = { zone_id: delivery.zoneId, address };
      if (typeof delivery.deliveryQuoteId === "string" && delivery.deliveryQuoteId) {
        payload.delivery_quote_id = delivery.deliveryQuoteId;
      }
    }
  }
  return { payload, errors };
}

type Storefront = {
  restaurant?: Json;
  store?: Json;
  published_at?: string;
  menu?: { menu_version_id?: string; etag?: string; categories?: Json[] };
  delivery_zones?: Json[];
  unavailable_item_ids?: string[];
};

function toMenu(front: Storefront) {
  const unavailable = new Set(front.unavailable_item_ids ?? []);
  const categories: Json[] = [];
  const products: Json[] = [];
  const groups = new Map<string, Json>();
  for (const category of front.menu?.categories ?? []) {
    categories.push({
      id: category.id,
      name: category.name,
      position: category.sort_order ?? 0,
    });
    for (const product of (category.products as Json[] | undefined) ?? []) {
      const productGroups = (product.modifier_groups as Json[] | undefined) ?? [];
      for (const group of productGroups) {
        groups.set(String(group.id), {
          id: group.id,
          name: group.name,
          min: group.min_selections ?? 0,
          max: group.max_selections ?? 0,
          options: ((group.options as Json[] | undefined) ?? []).map((option) => ({
            id: option.id,
            name: option.name,
            price: option.price_adjustment_cents ?? 0,
          })),
        });
      }
      products.push({
        id: product.id,
        categoryId: category.id,
        name: product.name,
        ...(product.description ? { description: product.description } : {}),
        ...(product.image_url ? { imageUrl: product.image_url } : {}),
        price: product.price_cents,
        available: product.available !== false && !unavailable.has(String(product.id)),
        modifierGroupIds: productGroups.map((group) => group.id),
      });
    }
  }
  return {
    menuVersionId: front.menu?.menu_version_id,
    publishedAt: front.published_at,
    etag: front.menu?.etag,
    categories,
    products,
    modifierGroups: [...groups.values()],
  };
}

function toRuntime(front: Storefront, now: Date) {
  const store = front.store ?? {};
  const zones = front.delivery_zones ?? [];
  const prep = Number(store.avg_preparation_minutes ?? 30) || 30;
  const open = store.open_now === true && store.accepting_orders === true;
  const orderTypes: string[] = [];
  if (store.pickup_enabled !== false) orderTypes.push("pickup");
  if (store.delivery_enabled !== false && zones.length > 0) orderTypes.push("delivery");
  const slowest = zones.reduce((max, zone) => Math.max(max, Number(zone.max_minutes ?? 0)), 0);
  return {
    open,
    nextOpeningAt: null,
    orderTypes: open ? orderTypes : [],
    paymentMethods: Array.isArray(store.payment_methods) ? store.payment_methods : [],
    estimatedMinutes: { pickup: prep, delivery: prep + slowest || prep },
    unavailableItemIds: front.unavailable_item_ids ?? [],
    updatedAt: now.toISOString(),
  };
}

export function createCardapioHandler(deps: CardapioDeps) {
  const now = deps.now ?? (() => new Date());
  return async (request: Request): Promise<Response> => {
    const requestId = crypto.randomUUID();
    const baseHeaders = { "Cache-Control": "no-store", "X-Request-Id": requestId };

    const reply = (status: number, body: unknown, extra: HeadersInit = {}) =>
      new Response(JSON.stringify(body), {
        status,
        headers: { "Content-Type": "application/json", ...baseHeaders, ...extra },
      });

    const problem = (
      status: number,
      code: string,
      title: string,
      options: { errors?: FieldError[]; headers?: HeadersInit } = {},
    ) =>
      new Response(
        JSON.stringify({
          type: `/problems/${code}`,
          title,
          status,
          code,
          requestId,
          ...(options.errors ? { errors: options.errors } : {}),
        }),
        {
          status,
          headers: {
            "Content-Type": "application/problem+json",
            ...baseHeaders,
            ...options.headers,
          },
        },
      );

    const invalid = (errors: FieldError[]) =>
      problem(400, "CD-REQUEST-400-INVALID", "Requisição inválida", { errors });
    const unavailable = () => problem(503, "CD-API-503-UNAVAILABLE", "Serviço indisponível");

    // Recusa do banco ou do MobiPedidos (MP-...) vira problem+json com o status do código.
    const refused = (result: RpcResult) => {
      if (result.error === "mp" && typeof result.mp === "string") {
        const status = Number(/^MP-[A-Z]+-(\d{3})-/.exec(result.mp)?.[1] ?? 0);
        if (status >= 400 && status < 500) {
          return problem(status, `CD-${result.mp}`, "Operação recusada pelo cardápio");
        }
        return unavailable();
      }
      const known = result.error ? REFUSALS[result.error] : undefined;
      if (known) return problem(known.status, known.code, known.title);
      deps.log({
        message: "O banco devolveu uma recusa que a API não conhece.",
        code: "yatta_api_cardapio_unknown_refusal",
        requestId,
      });
      return unavailable();
    };

    // Resposta da Edge pedidos-logistics: JSON {code:'MP-DELIVERY-...'} em erro.
    const logisticsFailure = async (response: Response) => {
      const body = (await response.json().catch(() => null)) as Json | null;
      const code = typeof body?.code === "string" ? body.code : "";
      const status = Number(/^MP-[A-Z]+-(\d{3})-/.exec(code)?.[1] ?? response.status);
      if (status === 429) {
        return problem(429, "CD-API-429-RATE-LIMIT", "Limite de requisições excedido", {
          headers: { "Retry-After": response.headers.get("retry-after") ?? "60" },
        });
      }
      if (status >= 400 && status < 500) {
        return problem(status, `CD-${code || "LOGISTICS-4XX"}`, "Operação recusada pela logística");
      }
      return problem(502, "CD-LOGISTICS-502-UPSTREAM", "Operador logístico indisponível");
    };

    if (!deps.enabled) return problem(503, "CD-API-503-DISABLED", "API Cardápio indisponível");

    try {
      const url = new URL(request.url);
      const match = matchRoute(request.method, url.pathname);
      if (!match) return problem(404, "CD-API-404-NOT-FOUND", "Recurso não encontrado");
      if ("allow" in match) {
        return problem(405, "CD-API-405-METHOD", "Método não aceito neste recurso", {
          headers: { Allow: match.allow },
        });
      }
      const { route } = match;

      // Recebimento do operador logístico: sem OAuth. A assinatura HMAC é conferida por
      // pedidos-logistics (segredo da loja), que responde 403 sem revelar quais lojas existem.
      if (route.scope === null) {
        const merchant = request.headers.get("x-app-merchantid") ?? "";
        if (!merchant || !deps.allow(`webhook:${merchant}`, "webhook")) {
          return problem(429, "CD-API-429-RATE-LIMIT", "Limite de requisições excedido", {
            headers: { "Retry-After": "60" },
          });
        }
        const raw = await readBodyLimited(request, 262_144);
        if (raw === null) {
          return problem(413, "CD-REQUEST-413-TOO-LARGE", "Corpo da requisição muito grande");
        }
        const response = await deps.logistics({
          method: "POST",
          path:
            route.op === "receiveDeliveryUpdate"
              ? "/deliveryUpdate"
              : "/logistics/confirmationCode",
          body: raw,
          headers: {
            "x-app-merchantid": merchant,
            "x-app-signature": request.headers.get("x-app-signature") ?? "",
            "content-type": "application/json",
          },
        });
        if (response.ok) return reply(200, {});
        const failure = (await response.json().catch(() => null)) as Json | null;
        const status = response.status === 403 ? 401 : response.status;
        return problem(
          status >= 400 && status < 600 ? status : 400,
          `CD-LOGISTICS-${status}-WEBHOOK`,
          status === 401
            ? "Assinatura inválida"
            : typeof failure?.title === "string"
              ? failure.title
              : "Evento recusado",
        );
      }

      const unauthorized = () =>
        problem(401, "CD-AUTH-401-INVALID-TOKEN", "Token ausente, inválido ou expirado", {
          headers: { "WWW-Authenticate": "Bearer" },
        });
      const bearer = /^Bearer (\S+)$/i.exec(request.headers.get("authorization") ?? "")?.[1] ?? "";
      if (!TOKEN_PATTERN.test(bearer)) return unauthorized();

      const credential = await deps.introspect(await sha256Hex(bearer));
      if (!credential.active || !credential.api_client_id || !credential.empresa_id) {
        return unauthorized();
      }
      if (credential.environment !== deps.environment) {
        return problem(
          403,
          "CD-AUTH-403-ENVIRONMENT",
          "Credencial de outro ambiente, use o endereço correspondente",
        );
      }
      if (!Array.isArray(credential.scopes) || !credential.scopes.includes(route.scope)) {
        return problem(403, "CD-AUTH-403-SCOPE", "Credencial sem o escopo exigido");
      }
      if (!deps.allow(credential.api_client_id, "default")) {
        return problem(429, "CD-API-429-RATE-LIMIT", "Limite de requisições excedido", {
          headers: { "Retry-After": "60" },
        });
      }

      const scope: CredentialScope = {
        apiClientId: credential.api_client_id,
        empresaId: credential.empresa_id,
      };
      const base = { p_api_client_id: scope.apiClientId, p_empresa_id: scope.empresaId };
      const call = async (name: string, args: Record<string, unknown> = {}) =>
        (await deps.rpc(name, { ...base, ...args })) as RpcResult;

      // ---- Leituras ----------------------------------------------------------------------
      if (route.op === "listLogisticsOperators") return reply(200, { data: LOGISTICS_OPERATORS });

      if (route.op === "listStores" || route.op === "listOrderEvents") {
        const limitParam = url.searchParams.get("limit");
        const limit = limitParam === null ? DEFAULT_LIMIT : Number(limitParam);
        const cursor = url.searchParams.get("cursor");
        const errors: FieldError[] = [];
        if (!Number.isInteger(limit) || limit < 1 || limit > MAX_LIMIT) {
          errors.push({ field: "limit", message: "Use um número de 1 a 200." });
        }
        const events = route.op === "listOrderEvents";
        if (cursor !== null && !(events ? CURSOR_PATTERN : UUID_PATTERN).test(cursor)) {
          errors.push({ field: "cursor", message: "Use o cursor devolvido em page.nextCursor." });
        }
        if (errors.length) return invalid(errors);
        if (events) {
          const result = await call("eva_api_cd_order_events", {
            p_store_id: route.storeId,
            p_limit: limit,
            p_cursor: cursor,
          });
          return result.ok ? reply(200, result.data) : refused(result);
        }
        const result = (await call("eva_api_cd_stores_list", {
          p_limit: limit,
          p_cursor: cursor,
        })) as unknown as { data: unknown[]; page: unknown };
        return reply(200, { data: result.data, page: result.page });
      }

      if (route.op === "getStore") {
        const result = await call("eva_api_cd_store_get", { p_store_id: route.storeId });
        return result.ok ? reply(200, result.data) : refused(result);
      }

      if (route.op === "getStoreRuntime" || route.op === "getPublishedMenu") {
        const result = await call("eva_api_cd_store_storefront", { p_store_id: route.storeId });
        if (!result.ok) return refused(result);
        const front = result.data as Storefront;
        if (route.op === "getStoreRuntime") {
          return reply(200, toRuntime(front, now()), { "Cache-Control": "private, max-age=15" });
        }
        const menu = toMenu(front);
        const etag = `"${menu.etag ?? ""}"`;
        const cache = { "Cache-Control": "private, max-age=60", ETag: etag };
        if (request.headers.get("if-none-match") === etag) {
          return new Response(null, { status: 304, headers: { ...baseHeaders, ...cache } });
        }
        return reply(200, menu, cache);
      }

      if (route.op === "getOrder") {
        const result = await call("eva_api_cd_order_get", { p_order_id: route.orderId });
        return result.ok ? reply(200, result.data) : refused(result);
      }

      if (route.op === "getDeliveryStatus" || route.op === "getDeliveryTracking") {
        const result = await call(
          route.op === "getDeliveryStatus"
            ? "eva_api_cd_delivery_status"
            : "eva_api_cd_delivery_tracking",
          { p_order_id: route.orderId },
        );
        return result.ok ? reply(200, result.data) : refused(result);
      }

      if (route.op === "getStoreLogistics") {
        const result = await call("eva_api_cd_logistics_get", { p_store_id: route.storeId });
        return result.ok ? reply(200, result.data) : refused(result);
      }

      // ---- Escritas: corpo JSON e Idempotency-Key ----------------------------------------
      const raw = await readBodyLimited(request, MAX_BODY_BYTES);
      if (raw === null) {
        return problem(413, "CD-REQUEST-413-TOO-LARGE", "Corpo da requisição muito grande");
      }
      const bodyOptional = ["dispatchDelivery", "cancelDelivery", "notifyDeliveryReady"].includes(
        route.op,
      );
      let body: Json = {};
      if (raw.trim() || !bodyOptional) {
        const contentType = request.headers.get("content-type") ?? "";
        const parsed = contentType.toLowerCase().startsWith("application/json")
          ? parseJsonObject(raw)
          : null;
        if (!parsed) {
          return problem(400, "CD-REQUEST-400-INVALID-JSON", "Envie um objeto JSON no corpo");
        }
        body = parsed;
      }

      // Cotação não grava nada do parceiro: não pede chave. O endereço fica só como hash.
      if (route.op === "quoteDelivery") {
        const errors: FieldError[] = [];
        const address = validateAddress(body.address, "address", errors);
        if (errors.length || !address) return invalid(errors);
        const total = body.orderTotal ?? 0;
        if (!Number.isInteger(total) || (total as number) < 0 || (total as number) > 100_000_000) {
          return invalid([{ field: "orderTotal", message: "Valor em centavos." }]);
        }
        const found = await call("eva_api_cd_store_get", { p_store_id: route.storeId });
        if (!found.ok) return refused(found);
        const response = await deps.logistics({
          method: "POST",
          path: "/quote",
          body: JSON.stringify({
            slug: (found.data as Json).slug,
            address,
            subtotal_cents: total,
          }),
          headers: { "content-type": "application/json" },
        });
        if (!response.ok) return logisticsFailure(response);
        const quote = (await response.json().catch(() => ({}))) as Json;
        if (quote.mode === "quote") {
          return reply(200, {
            mode: "operator",
            deliveryQuoteId: quote.delivery_quote_id,
            fee: quote.fee_cents,
            estimatedMinutes: quote.eta_minutes,
            expiresAt: quote.expires_at,
          });
        }
        return reply(200, { mode: quote.mode === "pickup_only" ? "pickup_only" : "zone" });
      }

      const idempotencyKey = request.headers.get("idempotency-key") ?? "";
      if (!idempotencyKey) {
        return problem(400, "CD-IDEMPOTENCY-400-REQUIRED", "Envie o cabeçalho Idempotency-Key");
      }
      if (!IDEMPOTENCY_PATTERN.test(idempotencyKey)) {
        return problem(400, "CD-IDEMPOTENCY-400-INVALID", "Idempotency-Key fora do formato");
      }
      const requestHash = await sha256Hex(`${request.method}\n${url.pathname}\n${raw}`);
      const key = { p_idempotency_key: idempotencyKey, p_request_hash: requestHash };
      const replayHeaders = (result: RpcResult): HeadersInit =>
        result.replayed ? { "Idempotency-Replayed": "true" } : {};

      if (route.op === "updateItemAvailability") {
        if (typeof body.available !== "boolean") {
          return invalid([{ field: "available", message: "Informe true ou false." }]);
        }
        const result = await call("eva_api_cd_item_availability", {
          p_store_id: route.storeId,
          p_item_id: route.itemId,
          p_available: body.available,
          ...key,
        });
        return result.ok ? reply(200, result.data, replayHeaders(result)) : refused(result);
      }

      if (route.op === "createOrder") {
        const errors: FieldError[] = [];
        const externalOrderId = body.externalOrderId;
        const channel = body.channel;
        if (
          typeof externalOrderId !== "string" ||
          !externalOrderId.trim() ||
          externalOrderId.length > 120
        ) {
          errors.push({
            field: "externalOrderId",
            message: "Informe o id do pedido, até 120 caracteres.",
          });
        }
        if (typeof channel !== "string" || !channel.trim() || channel.length > 60) {
          errors.push({ field: "channel", message: "Informe o canal, até 60 caracteres." });
        }
        const built = buildOrderPayload(body);
        errors.push(...built.errors);
        if (errors.length) return invalid(errors);
        const result = await call("eva_api_cd_order_create", {
          p_store_id: route.storeId,
          p_channel: (channel as string).trim(),
          p_external_order_id: (externalOrderId as string).trim(),
          p_payload: built.payload,
          ...key,
        });
        if (!result.ok) return refused(result);
        const receipt = result.data as Json;
        // Pedido já criado para o mesmo par externalOrderId + canal volta com 200.
        return reply(receipt.idempotentReplay === true ? 200 : 201, receipt, replayHeaders(result));
      }

      if (route.op === "transitionOrder") {
        const errors: FieldError[] = [];
        if (!COMMANDS.includes(body.command as string)) {
          errors.push({ field: "command", message: "Comando desconhecido." });
        }
        if (!EXPECTED_STATUSES.includes(body.expectedStatus as string)) {
          errors.push({ field: "expectedStatus", message: "Status esperado inválido." });
        }
        if (!Number.isInteger(body.expectedVersion) || (body.expectedVersion as number) < 1) {
          errors.push({ field: "expectedVersion", message: "Versão esperada inválida." });
        }
        const reason = body.reasonCode ?? null;
        if (reason !== null && (typeof reason !== "string" || reason.length > 80)) {
          errors.push({ field: "reasonCode", message: "Até 80 caracteres." });
        }
        if (body.notes != null && (typeof body.notes !== "string" || body.notes.length > 500)) {
          errors.push({ field: "notes", message: "Até 500 caracteres." });
        }
        if (errors.length) return invalid(errors);
        const result = await call("eva_api_cd_order_transition", {
          p_order_id: route.orderId,
          p_command: body.command,
          p_expected_status: body.expectedStatus,
          p_expected_version: body.expectedVersion,
          p_reason_code: reason,
          ...key,
        });
        return result.ok ? reply(200, result.data, replayHeaders(result)) : refused(result);
      }

      if (route.op === "setStoreLogistics") {
        const errors: FieldError[] = [];
        if (
          typeof body.operatorId !== "string" ||
          !LOGISTICS_OPERATORS.some((o) => o.id === body.operatorId)
        ) {
          errors.push({
            field: "operatorId",
            message: "Use um operador de /cardapio/logistics/operators.",
          });
        }
        if (typeof body.enabled !== "boolean") {
          errors.push({ field: "enabled", message: "Informe true ou false." });
        }
        const auto = body.autoDispatchStatus ?? null;
        if (auto !== null && !AUTO_STATUSES.includes(auto as string)) {
          errors.push({
            field: "autoDispatchStatus",
            message: "Use confirmed, preparing, ready ou null.",
          });
        }
        const hasId = body.clientId !== undefined;
        const hasSecret = body.clientSecret !== undefined;
        if (hasId !== hasSecret) {
          errors.push({ field: "clientId", message: "Envie clientId e clientSecret juntos." });
        } else if (hasId) {
          const id = body.clientId;
          const secret = body.clientSecret;
          if (typeof id !== "string" || id.length < 3 || id.length > 200) {
            errors.push({ field: "clientId", message: "De 3 a 200 caracteres." });
          }
          if (typeof secret !== "string" || secret.length < 8 || secret.length > 512) {
            errors.push({ field: "clientSecret", message: "De 8 a 512 caracteres." });
          }
        }
        if (errors.length) return invalid(errors);
        const result = await call("eva_api_cd_logistics_set", {
          p_store_id: route.storeId,
          p_operator_id: body.operatorId,
          p_enabled: body.enabled,
          p_auto_status: auto,
          ...key,
        });
        if (!result.ok) return refused(result);
        if (hasId) {
          // O segredo vai direto ao cofre pelo handler de pedidos-logistics e nunca volta.
          const response = await deps.logistics({
            method: "PUT",
            path: "/credentials",
            body: JSON.stringify({
              restaurant_id: route.storeId,
              client_id: body.clientId,
              client_secret: body.clientSecret,
            }),
            headers: { "content-type": "application/json", authorization: "Bearer partner-api" },
            scope,
          });
          if (!response.ok) return logisticsFailure(response);
          const fresh = await call("eva_api_cd_logistics_get", { p_store_id: route.storeId });
          return fresh.ok ? reply(200, fresh.data) : refused(fresh);
        }
        return reply(200, result.data, replayHeaders(result));
      }

      // ---- Logística: despacho, cancelamento, pronto, problema ---------------------------
      const delivery = {
        dispatchDelivery: { path: "/dispatch", ready: false },
        cancelDelivery: { path: "/cancel", ready: false },
        notifyDeliveryReady: { path: "/ready", ready: true },
        reportDeliveryProblem: { path: "/problem", ready: false },
      }[
        route.op as
          | "dispatchDelivery"
          | "cancelDelivery"
          | "notifyDeliveryReady"
          | "reportDeliveryProblem"
      ];
      if (!delivery) return problem(404, "CD-API-404-NOT-FOUND", "Recurso não encontrado");

      const forward: Json = { order_id: route.orderId };
      if (route.op === "dispatchDelivery") {
        forward.idempotency_key = idempotencyKey;
      } else if (route.op === "cancelDelivery") {
        if (body.reason != null && (typeof body.reason !== "string" || body.reason.length > 200)) {
          return invalid([{ field: "reason", message: "Até 200 caracteres." }]);
        }
        forward.reason = "OTHER";
      } else if (route.op === "reportDeliveryProblem") {
        const errors: FieldError[] = [];
        if (typeof body.code !== "string" || !/^[A-Z_]{2,60}$/.test(body.code)) {
          errors.push({ field: "code", message: "Código do operador, como CUSTOMER_ABSENT." });
        }
        if (
          body.description != null &&
          (typeof body.description !== "string" || body.description.length > 500)
        ) {
          errors.push({ field: "description", message: "Até 500 caracteres." });
        }
        const action = body.action ?? "RETURN_TO_STORE";
        if (!PROBLEM_ACTIONS.includes(action as string)) {
          errors.push({
            field: "action",
            message: "Use RETURN_TO_STORE, DELIVER_PRODUCT ou CANCEL_DELIVERY.",
          });
        }
        if (errors.length) return invalid(errors);
        forward.reason = body.code;
        forward.action = action;
        if (typeof body.description === "string") forward.message = body.description;
      }
      const response = await deps.logistics({
        method: "POST",
        path: delivery.path,
        body: JSON.stringify(forward),
        headers: { "content-type": "application/json", authorization: "Bearer partner-api" },
        scope,
      });
      if (!response.ok) return logisticsFailure(response);
      const status = await call("eva_api_cd_delivery_status", { p_order_id: route.orderId });
      return status.ok ? reply(202, status.data) : refused(status);
    } catch {
      deps.log({
        message: "Não consegui atender a API Cardápio porque o banco não respondeu.",
        code: "yatta_api_cardapio_failed",
        requestId,
      });
      return unavailable();
    }
  };
}
