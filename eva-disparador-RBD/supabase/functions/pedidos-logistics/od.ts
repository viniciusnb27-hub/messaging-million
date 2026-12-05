// Open Delivery v1.7.1, seção Logistics: tipos, mapeamento e cliente. Sem dependência de Deno ou Node:
// só fetch e Web Crypto, para rodar na edge e no teste. Dinheiro entra em centavos inteiros.
// Fonte: versions/1.7.1/openapi.yaml de Abrasel-Nacional/opendelivery.

export const DELIVERY_EVENTS = [
  "PENDING",
  "ACCEPTED",
  "REJECTED",
  "PICKUP_ONGOING",
  "ARRIVED_AT_MERCHANT",
  "ORDER_PICKED",
  "DELIVERY_ONGOING",
  "ARRIVED_AT_CUSTOMER",
  "ORDER_DELIVERED",
  "RETURNING_TO_MERCHANT",
  "RETURNED_TO_MERCHANT",
  "DELIVERY_FINISHED",
  "CANCELLED",
] as const;
export type DeliveryEventType = (typeof DELIVERY_EVENTS)[number];

export type Json = Record<string, unknown>;

// ---------------------------------------------------------------------------
// Assinatura dos webhooks: HMAC SHA256 hex minúsculo do corpo, com o client secret como chave.
// ---------------------------------------------------------------------------
const encoder = new TextEncoder();

function toHex(buffer: ArrayBuffer): string {
  return Array.from(new Uint8Array(buffer), (b) => b.toString(16).padStart(2, "0")).join("");
}

export async function signBody(secret: string, body: string): Promise<string> {
  const key = await crypto.subtle.importKey(
    "raw",
    encoder.encode(secret),
    { name: "HMAC", hash: "SHA-256" },
    false,
    ["sign"],
  );
  return toHex(await crypto.subtle.sign("HMAC", key, encoder.encode(body)));
}

export async function sha256Hex(value: string): Promise<string> {
  return toHex(await crypto.subtle.digest("SHA-256", encoder.encode(value)));
}

export function constantTimeEqual(a: string, b: string): boolean {
  if (a.length !== b.length) return false;
  let diff = 0;
  for (let i = 0; i < a.length; i += 1) diff |= a.charCodeAt(i) ^ b.charCodeAt(i);
  return diff === 0;
}

export async function verifySignature(
  secret: string | null | undefined,
  body: string,
  header: string | null,
): Promise<boolean> {
  if (!secret || !header) return false;
  const expected = await signBody(secret, body);
  return constantTimeEqual(expected, header.trim().toLowerCase());
}

// ---------------------------------------------------------------------------
// Mapeamento pedidos -> Open Delivery.
// ---------------------------------------------------------------------------
export interface Price {
  value: number;
  currency: "BRL";
}

export function price(cents: number): Price {
  if (!Number.isInteger(cents) || cents < 0) throw new Error("price: centavos inválidos");
  return { value: Number((cents / 100).toFixed(2)), currency: "BRL" };
}

export function centsFromPrice(p: unknown): number | null {
  const value = (p as { value?: unknown } | null | undefined)?.value;
  const n = typeof value === "number" ? value : typeof value === "string" ? Number(value) : NaN;
  if (!Number.isFinite(n) || n < 0) return null;
  return Math.round(n * 100);
}

function formatCep(raw: unknown): string {
  const digits = String(raw ?? "").replace(/\D/g, "");
  return digits.length === 8 ? `${digits.slice(0, 5)}-${digits.slice(5)}` : digits;
}

export function toOdAddress(a: Json, kind: "pickup" | "delivery"): Json {
  const district = kind === "pickup" ? a.district : (a.neighborhood ?? a.district);
  const out: Json = {
    country: "BR",
    state: `BR-${String(a.state ?? "").toUpperCase()}`,
    city: String(a.city ?? ""),
    district: String(district ?? ""),
    street: String(a.street ?? ""),
    number: String(a.number ?? ""),
    postalCode: formatCep(a.postal_code),
    complement: String(a.complement ?? ""),
  };
  // Coordenada só da loja: a do cliente mudaria o frete sem mudar o endereço cobrado.
  if (kind === "pickup" && typeof a.latitude === "number") out.latitude = a.latitude;
  if (kind === "pickup" && typeof a.longitude === "number") out.longitude = a.longitude;
  return out;
}

export interface Profile {
  pickup_address: Json;
  pickup_instructions?: string | null;
  vehicle_types: string[];
  container: string;
  container_size: string;
  default_weight_grams: number;
  pickup_limit_minutes: number;
  delivery_limit_minutes: number;
  return_to_merchant: boolean;
  can_combine: boolean;
  additional_price_percentual: number;
}

function vehicleOf(p: Profile): Json {
  return { type: p.vehicle_types, container: p.container, containerSize: p.container_size };
}

export interface QuoteInput {
  merchant: { id: string; name: string };
  profile: Profile;
  deliveryAddress: Json;
  subtotalCents: number;
  onlinePayment: boolean;
  now: Date;
}

export function buildAvailabilityRequest(input: QuoteInput): Json {
  const p = input.profile;
  return {
    merchant: { id: input.merchant.id, name: input.merchant.name },
    pickupAddress: {
      ...toOdAddress(p.pickup_address, "pickup"),
      ...(p.pickup_instructions ? { instructions: p.pickup_instructions } : {}),
    },
    returnToMerchant: p.return_to_merchant,
    canCombine: p.can_combine,
    deliveryAddress: toOdAddress(input.deliveryAddress, "delivery"),
    vehicle: vehicleOf(p),
    limitTimes: {
      pickupLimit: p.pickup_limit_minutes,
      deliveryLimit: p.delivery_limit_minutes,
      orderCreatedAt: input.now.toISOString(),
    },
    totalOrderPrice: price(input.subtotalCents),
    totalWeight: p.default_weight_grams,
    additionalPricePercentual: p.additional_price_percentual,
    onlinePayment: input.onlinePayment,
  };
}

export interface AttemptContext {
  dispatch_id: string;
  attempt_no: number;
  restaurant_id: string;
  order: {
    id: string;
    number: string;
    created_at: string;
    total_cents: number;
    delivery_fee_cents: number;
    payment_method: string;
    payment_status: string;
    customer_name: string;
    notes?: string | null;
    delivery_address: Json;
  };
  phone?: string | null;
  items: Array<{ name: string; quantity: number }>;
  merchant: { id: string; name: string };
  profile: Profile;
}

const OFFLINE_TYPE: Record<string, string> = {
  cash: "CASH",
  pix: "PIX",
  credit_card: "CREDIT",
  debit_card: "DEBIT",
  online: "OTHER",
};

// Pagamento: pago no site => ONLINE; senão OFFLINE com o valor total (inclui a taxa) no meio escolhido.
export function buildPayments(order: AttemptContext["order"]): Json {
  const online = order.payment_status === "paid" || order.payment_status === "authorized";
  if (online) return { method: "ONLINE" };
  const type = OFFLINE_TYPE[order.payment_method] ?? "OTHER";
  return {
    method: "OFFLINE",
    wirelessPos: type === "CREDIT" || type === "DEBIT",
    offlineMethod: [{ type, amount: price(order.total_cents) }],
  };
}

export function buildDeliveryOrder(ctx: AttemptContext): Json {
  const p = ctx.profile;
  const o = ctx.order;
  const body: Json = {
    orderId: o.id,
    orderDisplayId: o.number,
    merchant: { id: ctx.merchant.id, name: ctx.merchant.name },
    pickupAddress: {
      ...toOdAddress(p.pickup_address, "pickup"),
      ...(p.pickup_instructions ? { instructions: p.pickup_instructions } : {}),
    },
    notifyReadyForPickup: true,
    notifyPickup: false,
    notifyConclusion: false,
    returnToMerchant: p.return_to_merchant,
    canCombine: p.can_combine,
    confirmationCodeRequired: false,
    deliveryAddress: toOdAddress(o.delivery_address, "delivery"),
    customerName: o.customer_name,
    vehicle: vehicleOf(p),
    limitTimes: {
      pickupLimit: p.pickup_limit_minutes,
      deliveryLimit: p.delivery_limit_minutes,
      orderCreatedAt: new Date(o.created_at).toISOString(),
    },
    totalOrderPrice: price(o.total_cents),
    orderDeliveryFee: price(o.delivery_fee_cents),
    totalWeight: p.default_weight_grams,
    items: ctx.items.map((i) => ({ name: i.name, quantity: i.quantity })),
    additionalPricePercentual: p.additional_price_percentual,
    payments: buildPayments(o),
  };
  if (o.notes) body.specialInstructions = String(o.notes).slice(0, 500);
  if (ctx.phone) {
    // Telefone completo só aqui, só para o motoboy; nunca em log nem em resposta.
    body.customerPhone = ctx.phone;
  }
  return body;
}

// ---------------------------------------------------------------------------
// Cliente do Logistic Service.
// ---------------------------------------------------------------------------
export class OdError extends Error {
  constructor(
    readonly kind: "unavailable" | "auth" | "rejected" | "not_found" | "invalid",
    readonly status: number,
    message: string,
  ) {
    super(message);
  }
}

export interface OdClientOptions {
  restaurantId: string; // escopo do token: credencial de uma loja nunca serve a outra
  baseUrl: string; // inclui /v1
  tokenUrl: string; // normalmente <origem>/oauth/token
  credentials: { clientId: string; clientSecret: string };
  fetchFn: typeof fetch;
  timeoutMs?: number;
  now?: () => number;
  // Teto da validade do token em segundos: a Foody devolve expires_in fora do padrão (ver providers.ts).
  maxTokenTtlSeconds?: number;
  // Cotação com token (Foody) ou sem (Freemobi, comportamento original).
  availabilityAuth?: boolean;
}

const tokenCache = new WeakMap<object, Map<string, { token: string; expiresAt: number }>>();

export class OdClient {
  private readonly timeoutMs: number;
  private readonly now: () => number;
  constructor(
    private readonly o: OdClientOptions,
    private readonly cacheScope: object = o.fetchFn,
  ) {
    this.timeoutMs = o.timeoutMs ?? 8000;
    this.now = o.now ?? Date.now;
  }

  private async raw(url: string, init: RequestInit): Promise<Response> {
    const controller = new AbortController();
    const timer = setTimeout(() => controller.abort(), this.timeoutMs);
    try {
      return await this.o.fetchFn(url, { ...init, signal: controller.signal, redirect: "error" });
    } catch (_e) {
      throw new OdError("unavailable", 0, "logistic service unreachable");
    } finally {
      clearTimeout(timer);
    }
  }

  async token(force = false): Promise<string> {
    let bucket = tokenCache.get(this.cacheScope);
    if (!bucket) {
      bucket = new Map();
      tokenCache.set(this.cacheScope, bucket);
    }
    const secretHash = await sha256Hex(this.o.credentials.clientSecret);
    const key = [
      this.o.restaurantId,
      this.o.tokenUrl,
      this.o.credentials.clientId,
      secretHash,
    ].join("|");
    const hit = bucket.get(key);
    if (!force && hit && hit.expiresAt - 30_000 > this.now()) return hit.token;
    const res = await this.raw(this.o.tokenUrl, {
      method: "POST",
      headers: { "content-type": "application/x-www-form-urlencoded", accept: "application/json" },
      body: new URLSearchParams({
        grant_type: "client_credentials",
        client_id: this.o.credentials.clientId,
        client_secret: this.o.credentials.clientSecret,
      }).toString(),
    });
    if (res.status === 401 || res.status === 403)
      throw new OdError("auth", res.status, "token refused");
    if (!res.ok)
      throw new OdError(
        res.status >= 500 ? "unavailable" : "invalid",
        res.status,
        "token request failed",
      );
    const data = (await res.json().catch(() => null)) as {
      access_token?: unknown;
      expires_in?: unknown;
    } | null;
    if (!data || typeof data.access_token !== "string" || !data.access_token) {
      throw new OdError("invalid", res.status, "token response without access_token");
    }
    const raw = typeof data.expires_in === "number" && data.expires_in > 0 ? data.expires_in : 300;
    const ttl = Math.min(raw, this.o.maxTokenTtlSeconds ?? 86_400);
    bucket.set(key, { token: data.access_token, expiresAt: this.now() + ttl * 1000 });
    return data.access_token;
  }

  private async call(
    method: "GET" | "POST",
    path: string,
    body?: unknown,
    auth = true,
  ): Promise<{ status: number; data: unknown }> {
    const run = async (token: string | null) => {
      const headers: Record<string, string> = { accept: "application/json" };
      if (body !== undefined) headers["content-type"] = "application/json";
      if (token) headers.authorization = `Bearer ${token}`;
      return await this.raw(`${this.o.baseUrl}${path}`, {
        method,
        headers,
        body: body === undefined ? undefined : JSON.stringify(body),
      });
    };
    let res = await run(auth ? await this.token() : null);
    if (auth && res.status === 401) res = await run(await this.token(true));
    const data = await res.json().catch(() => null);
    if (res.status === 401 || res.status === 403)
      throw new OdError("auth", res.status, "request not authorized");
    if (res.status === 404) throw new OdError("not_found", res.status, "not found");
    if (res.status >= 500) throw new OdError("unavailable", res.status, "logistic service error");
    if (!res.ok)
      throw new OdError(
        res.status === 422 ? "rejected" : "invalid",
        res.status,
        `request refused (${res.status})`,
      );
    return { status: res.status, data };
  }

  availability(body: Json) {
    return this.call("POST", "/logistics/availability", body, this.o.availabilityAuth === true);
  }
  newDelivery(body: Json) {
    return this.call("POST", "/logistics/delivery", body);
  }
  readyForPickup(orderId: string) {
    return this.call("POST", `/logistics/readyForPickup/${encodeURIComponent(orderId)}`);
  }
  orderPicked(orderId: string, body: Json = {}) {
    return this.call("POST", `/logistics/orderPicked/${encodeURIComponent(orderId)}`, body);
  }
  finishDelivery(orderId: string, body: Json) {
    return this.call("POST", `/logistics/finishDelivery/${encodeURIComponent(orderId)}`, body);
  }
  handleProblem(orderId: string, body: Json) {
    return this.call("POST", `/logistics/handleProblem/${encodeURIComponent(orderId)}`, body);
  }
  cancel(orderId: string, body: Json) {
    return this.call("POST", `/logistics/cancel/${encodeURIComponent(orderId)}`, body);
  }
  details(orderId: string) {
    return this.call("GET", `/logistics/delivery/${encodeURIComponent(orderId)}`);
  }
}

// Resposta de /logistics/availability => {fee_cents, eta_minutes, vehicle} ou null (sem preço = indisponível).
export function parseAvailability(
  data: unknown,
): { feeCents: number; etaMinutes: number | null; vehicle: string | null } | null {
  const d = data as {
    deliveryPrice?: { price?: unknown };
    orderDeliveryFee?: unknown;
    ETAs?: { deliveryEtaInMinutes?: unknown };
    vehicles?: { availableVehicles?: unknown; vehiclesAvailable?: { type?: unknown } };
  } | null;
  // Foody devolve a taxa em orderDeliveryFee (já com o retorno somado); Freemobi em deliveryPrice.price.
  const fee = centsFromPrice(d?.deliveryPrice?.price) ?? centsFromPrice(d?.orderDeliveryFee);
  if (fee === null) return null;
  if (typeof d?.vehicles?.availableVehicles === "number" && d.vehicles.availableVehicles <= 0)
    return null;
  const eta =
    typeof d?.ETAs?.deliveryEtaInMinutes === "number"
      ? Math.max(0, Math.round(d.ETAs.deliveryEtaInMinutes))
      : null;
  const t = d?.vehicles?.vehiclesAvailable?.type;
  const vehicle =
    Array.isArray(t) && typeof t[0] === "string" ? t[0] : typeof t === "string" ? t : null;
  return { feeCents: fee, etaMinutes: eta, vehicle };
}

export function isDeliveryEvent(v: unknown): v is DeliveryEventType {
  return typeof v === "string" && (DELIVERY_EVENTS as readonly string[]).includes(v);
}

// Chave de dedupe do webhook: o mesmo evento reenviado gera a mesma chave.
export async function eventDedupeKey(evt: Json): Promise<string> {
  const e = (evt.event ?? {}) as Json;
  return await sha256Hex(
    `${evt.deliveryId ?? ""}|${evt.orderId ?? ""}|${e.type ?? ""}|${e.datetime ?? ""}`,
  );
}

// Código de confirmação de entrega derivado do segredo da loja (4 dígitos). Ver "Pedidos à coordenação".
export async function expectedConfirmationCode(secret: string, orderId: string): Promise<string> {
  const sig = await signBody(secret, `confirmation:${orderId}`);
  return String(parseInt(sig.slice(0, 8), 16) % 10000).padStart(4, "0");
}
