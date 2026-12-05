// Adaptador genérico Open Delivery v1.7.1, Order API. O MobiPedidos é o Software Service e
// consome a API do app de pedido (Ordering Application). Cada parceiro é uma linha de
// pedidos_private.channel_od_partners; nada de código por parceiro além dos quirks abaixo.
// Fonte: versions/1.7.1/openapi.yaml de Abrasel-Nacional/opendelivery.
//
// Só fetch e Web Crypto, para rodar na edge e no teste. Dinheiro sai em centavos inteiros.
import {
  type CancellationReason,
  type CanonicalEventType,
  type CanonicalItem,
  type CanonicalOrder,
  type ChannelAdapter,
  type ChannelContext,
  ChannelError,
  type ChannelEvent,
  type OutboundCommand,
  type StoreState,
} from "../ports.ts";

type Json = Record<string, unknown>;

export type OdQuirks = {
  /** Corpo do POST do token: form (spec) ou json. */
  token_body?: "form" | "json";
  /** grant_type do token. Padrão client_credentials (spec). */
  token_grant_type?: string;
  /** Polling com o cabeçalho x-polling-merchants (necessário no modo app_token). */
  polling_merchants_header?: boolean;
  /** false: o app não tem /preparing; o comando vira no-op. */
  send_preparing?: boolean;
  /** 422 em comando repetido é tratado como já aplicado. */
  repeat_status_conflict_ok?: boolean;
  /** metadata do evento vem como string JSON. */
  event_metadata_json_string?: boolean;
  /** Assinatura própria nas chamadas de saída. Nenhuma é suportada: o parceiro não roda. */
  request_signature?: string;
  [key: string]: unknown;
};

export type OdPartner = {
  channel_code: string;
  base_url: string | null;
  auth_url: string | null;
  auth_mode: "client_credentials" | "app_token" | "shop_token";
  events_mode: "polling" | "webhook" | "both";
  app_id: string | null;
  quirks: OdQuirks;
};

export type OdCredentials = {
  client_id?: string | null;
  client_secret?: string | null;
  access_token?: string | null;
  webhook_secret?: string | null;
};

export type OdAdapterOptions = {
  partner: OdPartner;
  /** Lê o cofre pela loja no canal. Lança se a loja não está conectada. */
  credentials: (merchantId: string) => Promise<OdCredentials>;
  fetchFn: typeof fetch;
  now?: () => number;
  timeoutMs?: number;
};

const OD_EVENT_MAP: Record<string, CanonicalEventType> = {
  CREATED: "order.placed",
  CONFIRMED: "order.confirmed",
  PREPARING: "order.preparing",
  READY_FOR_PICKUP: "order.ready",
  DISPATCHED: "order.dispatched",
  PICKED_UP: "order.concluded",
  DELIVERED: "order.concluded",
  CONCLUDED: "order.concluded",
  CANCELLED: "order.cancelled",
  // O app pede para cancelar: fica anotado para revisão humana (accept/deny não automatizado).
  ORDER_CANCELLATION_REQUEST: "order.cancellation_requested",
  // Nosso pedido de cancelamento foi negado pelo app.
  CANCELLATION_REQUEST_DENIED: "order.cancellation_failed",
};

export function mapOdEventType(eventType: string): CanonicalEventType {
  return OD_EVENT_MAP[eventType] ?? "other";
}

/** RequestCancelled.code da spec 1.7.1. */
export const OD_CANCELLATION_REASONS: CancellationReason[] = [
  { code: "SYSTEMIC_ISSUES", description: "Problemas no sistema" },
  { code: "DUPLICATE_APPLICATION", description: "Pedido duplicado" },
  { code: "UNAVAILABLE_ITEM", description: "Item indisponível" },
  { code: "RESTAURANT_WITHOUT_DELIVERY_PERSON", description: "Loja sem entregador" },
  { code: "OUTDATED_MENU", description: "Cardápio desatualizado" },
  { code: "ORDER_OUTSIDE_THE_DELIVERY_AREA", description: "Fora da área de entrega" },
  { code: "BLOCKED_CUSTOMER", description: "Cliente bloqueado" },
  { code: "OUTSIDE_DELIVERY_HOURS", description: "Fora do horário de entrega" },
  { code: "INTERNAL_DIFFICULTIES_OF_THE_RESTAURANT", description: "Dificuldades internas da loja" },
  { code: "RISK_AREA", description: "Área de risco" },
  { code: "DELIVERY_PROBLEM", description: "Problema na entrega" },
];

// ---------------------------------------------------------------------------
// Valores. A spec manda decimal com até 4 casas; o banco quer centavos e
// orders_total_check: total = subtotal + entrega + adicional - desconto.
// ---------------------------------------------------------------------------
function invalid(): never {
  throw new ChannelError("MP-CHANNEL-400-ORDER", false);
}

function totalsMismatch(): never {
  throw new ChannelError("MP-CHANNEL-422-TOTALS", false);
}

export function priceCents(price: unknown): number {
  if (!price || typeof price !== "object") invalid();
  const p = price as { value?: unknown; currency?: unknown };
  const value = typeof p.value === "string" ? Number(p.value) : p.value;
  if (typeof value !== "number" || !Number.isFinite(value) || value < 0) invalid();
  if (p.currency !== undefined && p.currency !== "BRL") invalid();
  return Math.round(value * 100);
}

function str(value: unknown, max: number): string | undefined {
  if (typeof value !== "string") return undefined;
  const trimmed = value.trim();
  return trimmed ? trimmed.slice(0, max) : undefined;
}

const PENDING_METHOD: Record<string, CanonicalOrder["payment"]["method"]> = {
  CASH: "cash",
  PIX: "pix",
  CREDIT: "credit_card",
  DEBIT: "debit_card",
  CREDIT_DEBIT: "credit_card",
  MEAL_VOUCHER: "credit_card",
  FOOD_VOUCHER: "credit_card",
};

function mapItem(raw: Json): CanonicalItem {
  const name = str(raw.name, 180) ?? invalid();
  const quantity = Number(raw.quantity);
  if (!Number.isFinite(quantity) || quantity <= 0) invalid();
  const unit = priceCents(raw.unitPrice);
  const lineTotal = priceCents(raw.totalPrice);
  const options = Array.isArray(raw.options) ? (raw.options as Json[]) : [];
  const modifiers = options.map((option) => {
    const optionQuantity = Number(option.quantity ?? 1);
    if (!Number.isFinite(optionQuantity) || optionQuantity <= 0) invalid();
    const optionName = str(option.name, 120) ?? invalid();
    // totalPrice da opção = quantity * unitPrice, por unidade do item (spec).
    const cents =
      option.totalPrice !== undefined
        ? priceCents(option.totalPrice)
        : Math.round(priceCents(option.unitPrice) * optionQuantity);
    return {
      sku: str(option.externalCode, 80),
      modifier_name: str(option.groupName, 120) ?? "Adicional",
      option_name: optionQuantity === 1 ? optionName : `${optionQuantity}x ${optionName}`,
      price_adjustment_cents: cents,
    };
  });
  const modifiersCents = modifiers.reduce((sum, m) => sum + m.price_adjustment_cents, 0);
  const notes = str(raw.specialInstructions, 500);
  const sku = str(raw.externalCode, 80);

  if (
    Number.isInteger(quantity) &&
    quantity <= 999 &&
    quantity * (unit + modifiersCents) === lineTotal
  ) {
    return { sku, name, quantity, unit_price_cents: unit, notes, modifiers };
  }
  // Quantidade fracionada (KG) ou arredondamento: uma linha com o total do canal, que é o
  // que o cliente pagou. As opções ficam com preço zero para o total fechar.
  const unitLabel = typeof raw.unit === "string" && raw.unit !== "UN" ? ` ${raw.unit}` : "x";
  return {
    sku,
    name: `${quantity}${unitLabel} ${name}`.slice(0, 180),
    quantity: 1,
    unit_price_cents: lineTotal,
    notes,
    modifiers: modifiers.map((m) => ({ ...m, price_adjustment_cents: 0 })),
  };
}

function mapAddress(raw: unknown): Record<string, unknown> | undefined {
  if (!raw || typeof raw !== "object") return undefined;
  const a = raw as Json;
  const state = typeof a.state === "string" ? a.state.replace(/^BR-/i, "").toUpperCase() : "";
  const out: Record<string, unknown> = {
    street: str(a.street, 200) ?? "",
    number: str(a.number, 40) ?? "",
    complement: str(a.complement, 200) ?? "",
    neighborhood: str(a.district, 120) ?? "",
    city: str(a.city, 120) ?? "",
    state,
    postal_code: typeof a.postalCode === "string" ? a.postalCode.replace(/\D/g, "") : "",
    reference: str(a.reference, 200) ?? "",
  };
  if (typeof a.latitude === "number") out.latitude = a.latitude;
  if (typeof a.longitude === "number") out.longitude = a.longitude;
  return out;
}

/**
 * Order (spec) -> CanonicalOrder. O total é recalculado em centavos a partir das linhas e
 * conferido contra total.* do app; diferença acima do arredondamento recusa o pedido.
 */
export function mapOdOrder(order: Json, partnerName = "canal"): CanonicalOrder {
  const id = str(order.id, 200) ?? invalid();
  const items = Array.isArray(order.items) ? (order.items as Json[]) : invalid();
  if (items.length === 0) invalid();
  const total = (order.total ?? invalid()) as Json;
  const payments = (order.payments ?? invalid()) as Json;

  const mapped = items.map(mapItem);
  const subtotal = mapped.reduce(
    (sum, item) =>
      sum +
      item.quantity *
        (item.unit_price_cents +
          (item.modifiers ?? []).reduce((s, m) => s + m.price_adjustment_cents, 0)),
    0,
  );
  // Tolerância: meio centavo por linha arredondada.
  const tolerance = items.length;
  if (Math.abs(subtotal - priceCents(total.itemsPrice)) > tolerance) totalsMismatch();

  // Taxas: entrega separada; serviço, gorjeta e pedido mínimo vão em additional_fee_cents.
  let deliveryFee = 0;
  let additionalFee = 0;
  const fees = Array.isArray(order.otherFees) ? (order.otherFees as Json[]) : [];
  for (const fee of fees) {
    const cents = priceCents(fee.price);
    if (fee.type === "DELIVERY_FEE") deliveryFee += cents;
    else additionalFee += cents;
  }
  const otherFeesTotal = priceCents(total.otherFees);
  if (fees.length === 0) additionalFee = otherFeesTotal;
  else if (Math.abs(deliveryFee + additionalFee - otherFeesTotal) > fees.length) totalsMismatch();

  const discount = priceCents(total.discount);
  const totalCents = subtotal + deliveryFee + additionalFee - discount;
  if (totalCents < 0) totalsMismatch();
  if (Math.abs(totalCents - priceCents(total.orderAmount)) > tolerance + fees.length) {
    totalsMismatch();
  }

  // Pago no canal: pending = 0. prepaid + pending fecha com o total recalculado.
  const pendingRaw = Number(payments.pending);
  const prepaidRaw = Number(payments.prepaid);
  if (!Number.isFinite(pendingRaw) || !Number.isFinite(prepaidRaw) || pendingRaw < 0) invalid();
  const pending = Math.min(Math.round(pendingRaw * 100), totalCents);
  const prepaid = totalCents - pending;
  if (Math.abs(prepaid - Math.round(prepaidRaw * 100)) > tolerance + fees.length) totalsMismatch();

  const methods = Array.isArray(payments.methods) ? (payments.methods as Json[]) : [];
  const pendingMethod = methods.find((m) => m.type === "PENDING");
  const method: CanonicalOrder["payment"]["method"] =
    pending === 0
      ? "online"
      : (PENDING_METHOD[String(pendingMethod?.method ?? "")] ?? "credit_card");

  const type = order.type;
  const orderType: CanonicalOrder["order_type"] =
    type === "DELIVERY"
      ? "delivery"
      : type === "TAKEOUT"
        ? "pickup"
        : type === "INDOOR"
          ? "dine_in"
          : invalid();

  const delivery = (order.delivery ?? {}) as Json;
  const address = orderType === "delivery" ? mapAddress(delivery.deliveryAddress) : undefined;
  if (orderType === "delivery" && !address) invalid();

  const customer = (order.customer ?? {}) as Json;
  const phoneObj = (customer.phone ?? {}) as Json;
  const phone = str(phoneObj.number, 40);
  const digits = phone?.replace(/\D/g, "") ?? "";

  const notes: string[] = [];
  const changeFor = Number(pendingMethod?.changeFor);
  if (pendingMethod?.method === "CASH" && Number.isFinite(changeFor) && changeFor > 0) {
    notes.push(`Troco para R$ ${changeFor.toFixed(2).replace(".", ",")}`);
  }
  const extra = str(order.extraInfo, 400);
  if (extra) notes.push(extra);

  const schedule = (order.schedule ?? {}) as Json;
  const deliveredBy = delivery.deliveredBy;

  return {
    external_order_id: id,
    display_code: str(order.displayId, 40),
    order_type: orderType,
    scheduled_for:
      order.orderTiming === "SCHEDULED" ? str(schedule.scheduledDateTimeStart, 40) : undefined,
    delivered_by:
      deliveredBy === "MARKETPLACE"
        ? "channel"
        : deliveredBy === "MERCHANT"
          ? "merchant"
          : undefined,
    notes: notes.length > 0 ? notes.join(" | ").slice(0, 500) : undefined,
    customer: {
      name: str(customer.name, 120) ?? `Cliente ${partnerName}`,
      phone,
      phone_last4: digits.length >= 4 ? digits.slice(-4) : undefined,
      // Ramal do telefone do app (central): serve como localizador, como no iFood.
      localizer: str(phoneObj.extension, 40),
    },
    delivery_address: address,
    items: mapped,
    subtotal_cents: subtotal,
    delivery_fee_cents: deliveryFee,
    additional_fee_cents: additionalFee,
    discount_cents: discount,
    total_cents: totalCents,
    // OD 1.7.1 não traz a comissão do app: fica nula até o parceiro informar fora da spec.
    channel_fee_cents: undefined,
    payment: { method, prepaid_cents: prepaid, pending_cents: pending },
  };
}

// ---------------------------------------------------------------------------
// Assinatura do webhook: HMAC SHA256, hex minúsculo, do corpo cru, com o client secret.
// ---------------------------------------------------------------------------
const encoder = new TextEncoder();

function toHex(buffer: ArrayBuffer): string {
  return Array.from(new Uint8Array(buffer), (b) => b.toString(16).padStart(2, "0")).join("");
}

export async function odSignature(secret: string, body: string): Promise<string> {
  const key = await crypto.subtle.importKey(
    "raw",
    encoder.encode(secret),
    { name: "HMAC", hash: "SHA-256" },
    false,
    ["sign"],
  );
  return toHex(await crypto.subtle.sign("HMAC", key, encoder.encode(body)));
}

function constantTimeEqual(a: string, b: string): boolean {
  if (a.length !== b.length) return false;
  let diff = 0;
  for (let i = 0; i < a.length; i += 1) diff |= a.charCodeAt(i) ^ b.charCodeAt(i);
  return diff === 0;
}

/**
 * Formato mínimo de um webhook Open Delivery: loja e assinatura (SHA256 hex) presentes. Roda antes de
 * qualquer consulta ao banco, para tráfego anônimo não gerar leitura. A assinatura em si só pode ser
 * conferida depois, porque o segredo está no Vault, por loja.
 */
export function odWebhookShapeOk(headers: Headers): boolean {
  const merchant = headers.get("x-app-merchantid")?.trim() ?? "";
  const signature = headers.get("x-app-signature")?.trim() ?? "";
  return merchant.length > 0 && merchant.length <= 120 && /^[0-9a-fA-F]{64}$/.test(signature);
}

// Token em cache por isolate: a spec pede reuso até perto de expirar.
const tokenCache = new Map<string, { token: string; expiresAt: number }>();

/** Só para teste. */
export function clearOdTokenCache(): void {
  tokenCache.clear();
}

type PendingAck = { scope: string; orderId: string; eventType: string };

const APP_SCOPE = "__app__";
const SUPPORTED_SIGNATURES: string[] = [];

export class OpenDeliveryAdapter implements ChannelAdapter {
  readonly channelCode: string;
  private readonly partner: OdPartner;
  private readonly quirks: OdQuirks;
  private readonly now: () => number;
  private readonly timeoutMs: number;
  private readonly pendingAcks = new Map<string, PendingAck>();

  constructor(private readonly options: OdAdapterOptions) {
    this.partner = options.partner;
    this.channelCode = options.partner.channel_code;
    this.quirks = options.partner.quirks ?? {};
    this.now = options.now ?? Date.now;
    this.timeoutMs = options.timeoutMs ?? 8000;
  }

  private get appMode(): boolean {
    return this.partner.auth_mode === "app_token";
  }

  private ensureRunnable(): void {
    if (!this.partner.base_url) throw new ChannelError("MP-CHANNEL-503-PARTNER_CONFIG", true);
    const signature = this.quirks.request_signature;
    if (signature && !SUPPORTED_SIGNATURES.includes(signature)) {
      throw new ChannelError("MP-CHANNEL-501-PARTNER_SIGNATURE", false);
    }
  }

  private async raw(url: string, init: RequestInit): Promise<Response> {
    const controller = new AbortController();
    const timer = setTimeout(() => controller.abort(), this.timeoutMs);
    try {
      return await this.options.fetchFn(url, {
        ...init,
        signal: controller.signal,
        redirect: "error",
      });
    } catch (_error) {
      throw new ChannelError("MP-CHANNEL-503-UPSTREAM", true);
    } finally {
      clearTimeout(timer);
    }
  }

  private async token(merchantId: string, force = false): Promise<string> {
    const creds = await this.options.credentials(merchantId);
    if (this.partner.auth_mode === "shop_token") {
      if (!creds.access_token) throw new ChannelError("MP-CHANNEL-401-CREDENTIALS", false);
      return creds.access_token;
    }
    if (!creds.client_id || !creds.client_secret || !this.partner.auth_url) {
      throw new ChannelError("MP-CHANNEL-401-CREDENTIALS", false);
    }
    const scope = this.appMode ? APP_SCOPE : merchantId;
    const fingerprint = toHex(
      await crypto.subtle.digest("SHA-256", encoder.encode(creds.client_secret)),
    );
    const key = [this.channelCode, scope, creds.client_id, fingerprint].join("|");
    const hit = tokenCache.get(key);
    if (!force && hit && hit.expiresAt - 60_000 > this.now()) return hit.token;

    const grantType = this.quirks.token_grant_type ?? "client_credentials";
    const fields = {
      grant_type: grantType,
      client_id: creds.client_id,
      client_secret: creds.client_secret,
    };
    const json = this.quirks.token_body === "json";
    const response = await this.raw(this.partner.auth_url, {
      method: "POST",
      headers: {
        accept: "application/json",
        "content-type": json ? "application/json" : "application/x-www-form-urlencoded",
      },
      body: json ? JSON.stringify(fields) : new URLSearchParams(fields).toString(),
    });
    if (response.status === 401 || response.status === 403) {
      await response.body?.cancel();
      throw new ChannelError("MP-CHANNEL-401-AUTH", false);
    }
    if (!response.ok) {
      await response.body?.cancel();
      throw new ChannelError("MP-CHANNEL-503-UPSTREAM", true);
    }
    const data = (await response.json().catch(() => null)) as Json | null;
    // A spec usa snake_case; aceita camelCase de quem segue o exemplo da doc.
    const token = data?.access_token ?? data?.accessToken;
    const ttlRaw = data?.expires_in ?? data?.expiresIn;
    if (typeof token !== "string" || !token) throw new ChannelError("MP-CHANNEL-502-TOKEN", true);
    const ttl = typeof ttlRaw === "number" && ttlRaw > 0 ? ttlRaw : 300;
    tokenCache.set(key, { token, expiresAt: this.now() + ttl * 1000 });
    return token;
  }

  private async request(
    merchantId: string,
    method: "GET" | "POST",
    path: string,
    options: { body?: unknown; headers?: Record<string, string> } = {},
  ): Promise<Response> {
    this.ensureRunnable();
    const send = async (token: string) => {
      const headers: Record<string, string> = {
        accept: "application/json",
        authorization: `Bearer ${token}`,
        ...options.headers,
      };
      if (options.body !== undefined) headers["content-type"] = "application/json";
      return await this.raw(`${this.partner.base_url}${path}`, {
        method,
        headers,
        body: options.body === undefined ? undefined : JSON.stringify(options.body),
      });
    };
    let response = await send(await this.token(merchantId));
    if (response.status === 401) {
      await response.body?.cancel();
      response = await send(await this.token(merchantId, true));
    }
    if (response.status === 401 || response.status === 403) {
      await response.body?.cancel();
      throw new ChannelError("MP-CHANNEL-401-AUTH", false);
    }
    if (response.status === 429 || response.status >= 500) {
      await response.body?.cancel();
      throw new ChannelError("MP-CHANNEL-503-UPSTREAM", true);
    }
    return response;
  }

  private toEvent(raw: Json, merchantId: string): ChannelEvent | null {
    const eventId = str(raw.eventId, 200);
    const orderId = str(raw.orderId, 200);
    const eventType = str(raw.eventType, 60);
    if (!eventId || !orderId || !eventType) return null;
    let metadata = raw.metadata as unknown;
    if (typeof metadata === "string" && this.quirks.event_metadata_json_string) {
      try {
        metadata = JSON.parse(metadata);
      } catch (_error) {
        metadata = undefined;
      }
    }
    const code =
      metadata && typeof metadata === "object" ? str((metadata as Json).code, 80) : undefined;
    return {
      externalEventId: eventId,
      externalMerchantId: merchantId,
      externalOrderId: orderId,
      type: mapOdEventType(eventType),
      externalStatus: eventType,
      occurredAt: str(raw.createdAt, 40),
      reasonCode: code,
    };
  }

  private async readEvents(response: Response): Promise<Json[]> {
    if (response.status === 204) {
      await response.body?.cancel();
      return [];
    }
    if (!response.ok) {
      await response.body?.cancel();
      throw new ChannelError("MP-CHANNEL-502-POLLING", true);
    }
    const data = await response.json().catch(() => null);
    return Array.isArray(data) ? (data as Json[]) : [];
  }

  async pollEvents(merchantIds: string[]): Promise<ChannelEvent[]> {
    if (this.partner.events_mode === "webhook" || merchantIds.length === 0) return [];
    const out: ChannelEvent[] = [];

    if (this.appMode) {
      // Uma credencial para todas as lojas: filtra pelo cabeçalho, em lotes de 100.
      for (let i = 0; i < merchantIds.length; i += 100) {
        const chunk = merchantIds.slice(i, i + 100);
        const headers: Record<string, string> = this.quirks.polling_merchants_header
          ? { "x-polling-merchants": chunk.join(",") }
          : {};
        const raw = await this.readEvents(
          await this.request(chunk[0], "GET", "/v1/events:polling", { headers }),
        );
        for (const item of raw) {
          // O evento da spec não traz a loja; com mais de uma, vem do pedido.
          const merchant =
            chunk.length === 1
              ? chunk[0]
              : (str(item.merchantId, 120) ?? (await this.orderMerchant(chunk[0], item)));
          if (!merchant) continue;
          const event = this.toEvent(item, merchant);
          if (!event) continue;
          this.pendingAcks.set(event.externalEventId, {
            scope: chunk[0],
            orderId: event.externalOrderId!,
            eventType: event.externalStatus!,
          });
          out.push(event);
        }
      }
      return out;
    }

    // Credencial por loja (spec): cada loja consulta com o próprio token.
    let failures = 0;
    let firstError: unknown = null;
    for (const merchantId of merchantIds) {
      try {
        const raw = await this.readEvents(
          await this.request(merchantId, "GET", "/v1/events:polling"),
        );
        for (const item of raw) {
          const event = this.toEvent(item, merchantId);
          if (!event) continue;
          this.pendingAcks.set(event.externalEventId, {
            scope: merchantId,
            orderId: event.externalOrderId!,
            eventType: event.externalStatus!,
          });
          out.push(event);
        }
      } catch (error) {
        failures += 1;
        firstError ??= error;
      }
    }
    if (failures === merchantIds.length && firstError) throw firstError;
    return out;
  }

  private async orderMerchant(scope: string, event: Json): Promise<string | undefined> {
    const orderId = str(event.orderId, 200);
    if (!orderId) return undefined;
    const response = await this.request(scope, "GET", `/v1/orders/${encodeURIComponent(orderId)}`);
    if (!response.ok) {
      await response.body?.cancel();
      return undefined;
    }
    const order = (await response.json().catch(() => null)) as Json | null;
    return str((order?.merchant as Json | undefined)?.id, 120);
  }

  async ackEvents(eventIds: string[]): Promise<void> {
    const byScope = new Map<string, Json[]>();
    for (const id of eventIds) {
      const pending = this.pendingAcks.get(id);
      if (!pending) continue; // veio por webhook: o 200 já é o ack
      const list = byScope.get(pending.scope) ?? [];
      list.push({ id, orderId: pending.orderId, eventType: pending.eventType });
      byScope.set(pending.scope, list);
    }
    for (const [scope, list] of byScope) {
      for (let i = 0; i < list.length; i += 100) {
        const response = await this.request(scope, "POST", "/v1/events/acknowledgment", {
          body: list.slice(i, i + 100),
        });
        await response.body?.cancel();
        if (!response.ok) throw new ChannelError("MP-CHANNEL-502-ACK", true);
      }
      for (const item of list) this.pendingAcks.delete(String(item.id));
    }
  }

  private merchantFor(context?: ChannelContext): string {
    const merchant = context?.merchantId;
    if (!merchant) throw new ChannelError("MP-CHANNEL-400-MERCHANT", false);
    return merchant;
  }

  async fetchOrder(externalOrderId: string, context?: ChannelContext): Promise<CanonicalOrder> {
    const merchant = this.merchantFor(context);
    const response = await this.request(
      merchant,
      "GET",
      `/v1/orders/${encodeURIComponent(externalOrderId)}`,
    );
    if (response.status === 404) {
      await response.body?.cancel();
      throw new ChannelError("MP-CHANNEL-404-EXTERNAL_ORDER", true, true);
    }
    if (!response.ok) {
      await response.body?.cancel();
      throw new ChannelError("MP-CHANNEL-502-ORDER", true);
    }
    const order = (await response.json().catch(() => null)) as Json | null;
    if (!order) throw new ChannelError("MP-CHANNEL-502-ORDER", true);
    const mapped = mapOdOrder(order, this.channelCode);
    if (mapped.external_order_id !== externalOrderId) invalid();
    return mapped;
  }

  listCancellationReasons(_externalOrderId: string): Promise<CancellationReason[]> {
    return Promise.resolve(OD_CANCELLATION_REASONS);
  }

  async sendCommand(command: OutboundCommand): Promise<void> {
    const merchant = this.merchantFor({ merchantId: command.merchantId });
    const id = encodeURIComponent(command.externalOrderId);
    let path: string;
    let body: unknown;
    switch (command.command) {
      case "confirm":
        path = `/v1/orders/${id}/confirm`;
        body = {
          createdAt: new Date(this.now()).toISOString(),
          orderExternalCode: command.orderId ?? command.externalOrderId,
        };
        break;
      case "start_preparation":
        if (this.quirks.send_preparing === false) return;
        path = `/v1/orders/${id}/preparing`;
        break;
      case "ready":
        path = `/v1/orders/${id}/readyForPickup`;
        break;
      case "dispatch":
        path = `/v1/orders/${id}/dispatch`;
        body = {};
        break;
      case "cancel": {
        const reason = OD_CANCELLATION_REASONS.find((r) => r.code === command.reasonCode);
        if (!reason) throw new ChannelError("MP-CHANNEL-400-REASON", false);
        path = `/v1/orders/${id}/requestCancellation`;
        body = { reason: reason.description, code: reason.code, mode: "MANUAL" };
        break;
      }
      default:
        throw new ChannelError("MP-CHANNEL-400-COMMAND", false);
    }
    const response = await this.request(merchant, "POST", path, { body });
    await response.body?.cancel();
    if (response.ok) return;
    if (response.status === 422 && this.quirks.repeat_status_conflict_ok) return;
    if (response.status === 404)
      throw new ChannelError("MP-CHANNEL-404-EXTERNAL_ORDER", false, true);
    throw new ChannelError("MP-CHANNEL-422-REJECTED", false);
  }

  /** O status da loja na spec é hospedado pelo Software Service (nós): não há o que consultar. */
  fetchStoreState(_merchantId: string): Promise<StoreState> {
    return Promise.resolve("unknown");
  }

  async parseWebhook(rawBody: string, headers: Headers): Promise<ChannelEvent[] | null> {
    if (this.partner.events_mode === "polling") return null;
    const merchantId = headers.get("x-app-merchantid")?.trim();
    const signature = headers.get("x-app-signature")?.trim().toLowerCase();
    if (!merchantId || !signature) return null;
    if (this.partner.app_id && headers.get("x-app-id") !== this.partner.app_id) return null;
    let creds: OdCredentials;
    try {
      creds = await this.options.credentials(merchantId);
    } catch (_error) {
      return null;
    }
    const secret = creds.webhook_secret ?? creds.client_secret;
    if (!secret) return null;
    if (!constantTimeEqual(await odSignature(secret, rawBody), signature)) return null;
    let parsed: unknown;
    try {
      parsed = JSON.parse(rawBody);
    } catch (_error) {
      return null;
    }
    const list = Array.isArray(parsed) ? parsed : [parsed];
    const events: ChannelEvent[] = [];
    for (const item of list) {
      if (!item || typeof item !== "object") return null;
      const event = this.toEvent(item as Json, merchantId);
      if (!event) return null;
      events.push(event);
    }
    return events;
  }
}
