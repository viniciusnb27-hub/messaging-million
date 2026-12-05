// Tradução da forma nossa (mobipedidos_od_get_order) para o Order do Open Delivery v1.7.1 e
// assinatura do webhook de saída. Sem rede e sem banco: tudo aqui é função pura e testável.
export type Json = Record<string, unknown>;

const encoder = new TextEncoder();

function toHex(buffer: ArrayBuffer): string {
  return Array.from(new Uint8Array(buffer), (b) => b.toString(16).padStart(2, "0")).join("");
}

/** X-App-Signature: HMAC SHA256 (hex) do corpo, com o client secret como chave (spec, /v1/newEvent). */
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

export const EVENT_TYPES = [
  "CREATED",
  "CONFIRMED",
  "PREPARATION_REQUESTED",
  "PREPARING",
  "DISPATCHED",
  "READY_FOR_PICKUP",
  "PICKUP_AREA_ASSIGNED",
  "PICKED_UP",
  "DELIVERED",
  "CONCLUDED",
  "CANCELLATION_REQUESTED",
  "CANCELLATION_REQUEST_DENIED",
  "CANCELLED",
  "ORDER_CANCELLATION_REQUEST",
  "CANCELLED_DENIED",
] as const;

export const CANCEL_CODES = [
  "SYSTEMIC_ISSUES",
  "DUPLICATE_APPLICATION",
  "UNAVAILABLE_ITEM",
  "RESTAURANT_WITHOUT_DELIVERY_PERSON",
  "OUTDATED_MENU",
  "ORDER_OUTSIDE_THE_DELIVERY_AREA",
  "BLOCKED_CUSTOMER",
  "OUTSIDE_DELIVERY_HOURS",
  "INTERNAL_DIFFICULTIES_OF_THE_RESTAURANT",
  "RISK_AREA",
  "DELIVERY_PROBLEM",
] as const;

const STATUS_EVENT: Record<string, string> = {
  new: "CREATED",
  confirmed: "CONFIRMED",
  preparing: "PREPARING",
  ready: "READY_FOR_PICKUP",
  out_for_delivery: "DISPATCHED",
  completed: "CONCLUDED",
  cancelled: "CANCELLED",
};

const PAYMENT_METHOD: Record<string, string> = {
  cash: "CASH",
  pix: "PIX",
  credit_card: "CREDIT",
  debit_card: "DEBIT",
  online: "OTHER",
};

export interface OurModifier {
  id: string;
  option_id: string | null;
  group_name: string;
  name: string;
  price_cents: number;
}

export interface OurItem {
  id: string;
  product_id: string | null;
  name: string;
  quantity: number;
  unit_price_cents: number;
  total_price_cents: number;
  notes: string | null;
  modifiers: OurModifier[];
}

/** Forma devolvida por pedidos.mobipedidos_od_get_order. */
export interface OurOrder {
  id: string;
  order_number: string;
  status: string;
  last_status: string;
  order_type: "delivery" | "pickup" | "dine_in";
  created_at: string;
  estimated_minutes: number | null;
  payment_method: string;
  payment_status: string;
  subtotal_cents: number;
  delivery_fee_cents: number;
  additional_fee_cents: number;
  discount_cents: number;
  total_cents: number;
  notes: string | null;
  delivery_address: Json | null;
  merchant: { id: string; name: string };
  customer: { id: string; name: string; phone: string | null; orders_count: number };
  items: OurItem[];
}

function price(cents: number): { value: number; currency: string } {
  return { value: Math.round(Number(cents ?? 0)) / 100, currency: "BRL" };
}

function plusMinutes(iso: string, minutes: number): string {
  return new Date(Date.parse(iso) + minutes * 60_000).toISOString();
}

function str(v: unknown): string {
  return v === null || v === undefined ? "" : String(v);
}

function formatCep(v: unknown): string {
  const d = str(v).replace(/\D/g, "");
  return d.length === 8 ? `${d.slice(0, 5)}-${d.slice(5)}` : d;
}

function num(v: unknown): number {
  return typeof v === "number" && Number.isFinite(v) ? v : 0;
}

/**
 * Endereço do cliente. A spec exige coordenadas; quando o pedido não tem, vai 0/0
 * (divergência anotada no README: o PDV deve usar o endereço em texto).
 */
export function toOdDeliveryAddress(a: Json | null): Json {
  const src = a ?? {};
  const state = str(src.state).toUpperCase();
  const street = str(src.street);
  const number = str(src.number);
  const district = str(src.neighborhood ?? src.district);
  const city = str(src.city);
  const complement = str(src.complement);
  const formatted = [
    [street, number].filter(Boolean).join(", "),
    complement,
    district,
    [city, state].filter(Boolean).join("/"),
  ]
    .filter(Boolean)
    .join(" - ");
  const out: Json = {
    country: "BR",
    state,
    city,
    district,
    street,
    number,
    formattedAddress: formatted,
    postalCode: formatCep(src.postal_code),
    coordinates: { latitude: num(src.latitude), longitude: num(src.longitude) },
  };
  if (complement) out.complement = complement;
  if (src.reference) out.reference = str(src.reference);
  return out;
}

export function toOdOrder(o: OurOrder): Json {
  const prepaid = o.payment_status === "paid" ? o.total_cents : 0;
  const pending = Math.max(0, o.total_cents - prepaid);
  const method = PAYMENT_METHOD[o.payment_method] ?? "OTHER";
  const methods: Json[] = [];
  if (prepaid > 0) methods.push({ value: prepaid / 100, currency: "BRL", type: "PREPAID", method });
  if (pending > 0 || methods.length === 0)
    methods.push({ value: pending / 100, currency: "BRL", type: "PENDING", method });

  const otherFees: Json[] = [];
  if (o.delivery_fee_cents > 0)
    otherFees.push({
      name: "Taxa de entrega",
      type: "DELIVERY_FEE",
      receivedBy: "MERCHANT",
      price: price(o.delivery_fee_cents),
    });
  if (o.additional_fee_cents > 0)
    otherFees.push({
      name: "Taxa de serviço",
      type: "SERVICE_FEE",
      receivedBy: "MERCHANT",
      price: price(o.additional_fee_cents),
    });

  const minutes = o.estimated_minutes && o.estimated_minutes > 0 ? o.estimated_minutes : 45;
  const ready = plusMinutes(o.created_at, minutes);

  const order: Json = {
    id: o.id,
    type:
      o.order_type === "delivery" ? "DELIVERY" : o.order_type === "pickup" ? "TAKEOUT" : "INDOOR",
    displayId: o.order_number,
    salesChannel: "MOBIPEDIDOS",
    category: "FOOD",
    createdAt: o.created_at,
    lastEvent: STATUS_EVENT[o.last_status] ?? STATUS_EVENT[o.status] ?? "CREATED",
    orderTiming: "INSTANT",
    preparationStartDateTime: o.created_at,
    merchant: { id: o.merchant.id, name: o.merchant.name },
    items: o.items.map((it, index) => {
      const item: Json = {
        id: it.id,
        index,
        name: it.name,
        externalCode: it.product_id ?? it.id,
        unit: "UN",
        quantity: it.quantity,
        unitPrice: price(it.unit_price_cents),
        totalPrice: price(it.total_price_cents),
      };
      if (it.notes) item.specialInstructions = it.notes;
      if (it.modifiers.length > 0)
        item.options = it.modifiers.map((m, i) => ({
          index: i,
          id: m.id,
          name: `${m.group_name}: ${m.name}`,
          externalCode: m.option_id ?? m.id,
          unit: "UN",
          quantity: it.quantity,
          unitPrice: price(m.price_cents),
          totalPrice: price(m.price_cents * it.quantity),
        }));
      return item;
    }),
    otherFees,
    total: {
      itemsPrice: price(o.subtotal_cents),
      otherFees: price(o.delivery_fee_cents + o.additional_fee_cents),
      discount: price(o.discount_cents),
      orderAmount: price(o.total_cents),
    },
    payments: { prepaid: prepaid / 100, pending: pending / 100, methods },
    customer: {
      id: o.customer.id,
      name: o.customer.name,
      phone: { number: o.customer.phone ?? "" },
      ordersCountOnMerchant: o.customer.orders_count,
    },
    sendPreparing: true,
    sendDelivered: true,
    sendPickedUp: true,
    sendTracking: false,
  };
  if (o.discount_cents > 0)
    order.discounts = [
      {
        amount: price(o.discount_cents),
        target: "CART",
        sponsorshipValues: [{ name: "MERCHANT", amount: price(o.discount_cents) }],
      },
    ];
  if (o.order_type === "delivery")
    order.delivery = {
      deliveredBy: "MERCHANT",
      deliveryAddress: toOdDeliveryAddress(o.delivery_address),
      estimatedDeliveryDateTime: ready,
    };
  else if (o.order_type === "pickup") order.takeout = { mode: "DEFAULT", takeoutDateTime: ready };
  else order.indoor = { mode: "DEFAULT", indoorDateTime: ready };
  if (o.notes) order.extraInfo = o.notes;
  return order;
}

/**
 * URL do webhook do parceiro. Só https, porta padrão ou alta, host com nome (sem IP literal) e
 * nada local. O banco já valida; aqui é a segunda trava antes do fetch (SSRF).
 */
export function safeWebhookUrl(raw: string | null | undefined): URL | null {
  if (!raw) return null;
  let url: URL;
  try {
    url = new URL(raw);
  } catch {
    return null;
  }
  if (url.protocol !== "https:" || url.username || url.password) return null;
  const host = url.hostname.toLowerCase();
  if (!host.includes(".") || /^[0-9.]+$/.test(host) || host.includes(":") || host.startsWith("["))
    return null;
  if (/(^|\.)(localhost|local|internal|lan|home|test|invalid)$/.test(host)) return null;
  return url;
}

function ipv4Parts(ip: string): number[] | null {
  const m = /^(\d{1,3})\.(\d{1,3})\.(\d{1,3})\.(\d{1,3})$/.exec(ip);
  if (!m) return null;
  const parts = m.slice(1).map(Number);
  return parts.every((n) => n <= 255) ? parts : null;
}

function publicIpv4(p: number[]): boolean {
  const [a, b, c] = p;
  if (a === 0 || a === 10 || a === 127 || a >= 224) return false;
  if (a === 100 && b >= 64 && b <= 127) return false; // CGNAT
  if (a === 169 && b === 254) return false; // link-local e metadata (169.254.169.254)
  if (a === 172 && b >= 16 && b <= 31) return false;
  if (a === 192 && b === 168) return false;
  if (a === 192 && b === 0 && (c === 0 || c === 2)) return false;
  if (a === 198 && (b === 18 || b === 19)) return false;
  if (a === 198 && b === 51 && c === 100) return false;
  if (a === 203 && b === 0 && c === 113) return false;
  return true;
}

function ipv6Groups(ip: string): number[] | null {
  let text = ip.toLowerCase().split("%")[0];
  const tail = /(\d{1,3}(?:\.\d{1,3}){3})$/.exec(text);
  if (tail) {
    const v4 = ipv4Parts(tail[1]);
    if (!v4) return null;
    text =
      text.slice(0, -tail[1].length) +
      ((v4[0] << 8) | v4[1]).toString(16) +
      ":" +
      ((v4[2] << 8) | v4[3]).toString(16);
  }
  const halves = text.split("::");
  if (halves.length > 2) return null;
  const head = halves[0] ? halves[0].split(":") : [];
  const rest = halves.length === 2 && halves[1] ? halves[1].split(":") : [];
  const missing = 8 - head.length - rest.length;
  if (halves.length === 1 ? head.length !== 8 : missing < 1) return null;
  const all = [...head, ...(halves.length === 2 ? Array(missing).fill("0") : []), ...rest];
  const nums = all.map((g) => (/^[0-9a-f]{1,4}$/.test(g) ? parseInt(g, 16) : NaN));
  return nums.length === 8 && nums.every((n) => !Number.isNaN(n)) ? nums : null;
}

/** true só para endereço roteável na internet pública (IPv4 e IPv6). Dúvida = false. */
export function isPublicIp(ip: string): boolean {
  const v4 = ipv4Parts(ip);
  if (v4) return publicIpv4(v4);
  const g = ipv6Groups(ip);
  if (!g) return false;
  const embedded = (hi: number, lo: number) => publicIpv4([hi >> 8, hi & 255, lo >> 8, lo & 255]);
  if (g.every((n) => n === 0)) return false; // ::
  if (g.slice(0, 7).every((n) => n === 0) && g[7] === 1) return false; // ::1
  if (g.slice(0, 5).every((n) => n === 0) && g[5] === 0xffff) return embedded(g[6], g[7]); // ::ffff:v4
  if (g.slice(0, 6).every((n) => n === 0)) return false; // ::v4 (obsoleto)
  if (g[0] === 0x64 && g[1] === 0xff9b && g.slice(2, 6).every((n) => n === 0))
    return embedded(g[6], g[7]); // NAT64
  if (g[0] === 0x2002) return embedded(g[1], g[2]); // 6to4
  if ((g[0] & 0xfe00) === 0xfc00) return false; // fc00::/7
  if ((g[0] & 0xffc0) === 0xfe80) return false; // fe80::/10
  if ((g[0] & 0xffc0) === 0xfec0) return false; // fec0::/10
  if ((g[0] & 0xff00) === 0xff00) return false; // multicast
  if (g[0] === 0x2001 && g[1] === 0x0db8) return false; // documentação
  if (g[0] === 0x2001 && g[1] === 0) return false; // Teredo
  if ((g[0] & 0xe000) !== 0x2000) return false; // só 2000::/3 é unicast global
  return true;
}

/** Resolve o host e exige que TODO endereço seja público. Sem endereço ou erro = recusa. */
export async function hostResolvesPublic(
  host: string,
  resolve: (host: string) => Promise<string[]>,
): Promise<boolean> {
  try {
    const addresses = await resolve(host);
    return addresses.length > 0 && addresses.every(isPublicIp);
  } catch {
    return false;
  }
}
