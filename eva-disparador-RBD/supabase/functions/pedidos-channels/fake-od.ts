// Fake de um Ordering Application Open Delivery v1.7.1 (Order API), para teste. Implementa em
// memória as rotas que o adaptador usa e recusa o que a spec recusa (token ausente, id fora do
// formato, ack de evento desconhecido). Não reproduz peculiaridade de parceiro algum.
type Json = Record<string, unknown>;

export type FakeOdOrderInput = {
  id: string;
  type?: "DELIVERY" | "TAKEOUT" | "INDOOR";
  displayId?: string;
  merchantId?: string;
  items: {
    name: string;
    quantity: number;
    unitPrice: number;
    externalCode?: string;
    unit?: string;
    options?: { name: string; quantity?: number; unitPrice: number; groupName?: string }[];
  }[];
  fees?: { type: "DELIVERY_FEE" | "SERVICE_FEE" | "TIP" | "MIN_ORDER_FEE"; price: number }[];
  discount?: number;
  /** Quanto ainda é pago na entrega. Omitido = tudo pago no app. */
  pending?: number;
  pendingMethod?: string;
  changeFor?: number;
};

const price = (value: number) => ({ value, currency: "BRL" });
const r4 = (n: number) => Math.round(n * 10000) / 10000;

export function buildOdOrder(input: FakeOdOrderInput): Json {
  const items = input.items.map((item, index) => {
    const options = (item.options ?? []).map((o, i) => {
      const quantity = o.quantity ?? 1;
      return {
        index: i + 1,
        id: crypto.randomUUID(),
        name: o.name,
        groupName: o.groupName ?? "Adicionais",
        quantity,
        unitPrice: price(o.unitPrice),
        subtotalPrice: price(r4(quantity * o.unitPrice)),
        totalPrice: price(r4(quantity * o.unitPrice)),
      };
    });
    const optionsPrice = options.reduce((s, o) => s + o.totalPrice.value, 0);
    return {
      index: index + 1,
      id: crypto.randomUUID(),
      name: item.name,
      externalCode: item.externalCode,
      unit: item.unit ?? "UN",
      quantity: item.quantity,
      unitPrice: price(item.unitPrice),
      optionsPrice: price(r4(optionsPrice)),
      subtotalPrice: price(r4(item.quantity * item.unitPrice)),
      totalPrice: price(r4(item.quantity * (item.unitPrice + optionsPrice))),
      options,
    };
  });
  const itemsPrice = r4(items.reduce((s, i) => s + i.totalPrice.value, 0));
  const fees = (input.fees ?? []).map((f) => ({
    name: f.type,
    type: f.type,
    receivedBy: "MARKETPLACE",
    price: price(f.price),
  }));
  const otherFees = r4(fees.reduce((s, f) => s + f.price.value, 0));
  const discount = input.discount ?? 0;
  const orderAmount = r4(itemsPrice + otherFees - discount);
  const pending = input.pending ?? 0;
  const type = input.type ?? "DELIVERY";
  return {
    id: input.id,
    type,
    displayId: input.displayId ?? "A1B2",
    createdAt: "2026-11-08T15:00:00Z",
    orderTiming: "INSTANT",
    preparationStartDateTime: "2026-11-08T15:00:00Z",
    merchant: { id: input.merchantId ?? "merchant-1", name: "Loja Teste" },
    items,
    otherFees: fees,
    discounts:
      discount > 0
        ? [
            {
              amount: price(discount),
              target: "CART",
              sponsorshipValues: [{ name: "MARKETPLACE", amount: price(discount) }],
            },
          ]
        : [],
    total: {
      itemsPrice: price(itemsPrice),
      otherFees: price(otherFees),
      discount: price(discount),
      orderAmount: price(orderAmount),
    },
    payments: {
      prepaid: r4(orderAmount - pending),
      pending,
      methods: [
        ...(orderAmount - pending > 0
          ? [
              {
                value: r4(orderAmount - pending),
                currency: "BRL",
                type: "PREPAID",
                method: "DIGITAL_WALLET",
              },
            ]
          : []),
        ...(pending > 0
          ? [
              {
                value: pending,
                currency: "BRL",
                type: "PENDING",
                method: input.pendingMethod ?? "CASH",
                changeFor: input.changeFor,
              },
            ]
          : []),
      ],
    },
    customer: {
      id: crypto.randomUUID(),
      name: "Maria Cliente",
      phone: { number: "0800123456", extension: "7788" },
      ordersCountOnMerchant: 1,
    },
    delivery:
      type === "DELIVERY"
        ? {
            deliveredBy: "MERCHANT",
            deliveryAddress: {
              country: "BR",
              state: "BR-PE",
              city: "Recife",
              district: "Boa Viagem",
              street: "Rua das Flores",
              number: "100",
              postalCode: "51020000",
              complement: "",
              latitude: -8.1,
              longitude: -34.9,
            },
          }
        : undefined,
  };
}

export type FakeOdOptions = {
  clientId?: string;
  clientSecret?: string;
  /** Aceita só este corpo/grant no token (para provar quirk). */
  tokenBody?: "form" | "json";
  tokenGrant?: string;
  tokenTtl?: number;
};

export class FakeOd {
  readonly orders = new Map<string, Json>();
  readonly calls: { method: string; path: string; body?: unknown; headers: Headers }[] = [];
  readonly acked: string[] = [];
  readonly statusPosts: { orderId: string; action: string; body?: unknown }[] = [];
  tokenRequests = 0;
  private events: Json[] = [];
  private issued = new Set<string>();
  /** Respostas forçadas por "METHOD path" (uma vez cada). */
  readonly forced: Record<string, number[]> = {};

  constructor(private readonly options: FakeOdOptions = {}) {}

  addOrder(order: Json): void {
    this.orders.set(String(order.id), order);
  }

  pushEvent(eventType: string, orderId: string, extra: Json = {}): string {
    const eventId = crypto.randomUUID();
    this.events.push({
      eventId,
      eventType,
      orderId,
      orderURL: `https://od.fake/v1/orders/${orderId}`,
      createdAt: "2026-11-08T15:00:00Z",
      ...extra,
    });
    return eventId;
  }

  readonly fetch: typeof fetch = async (input, init) => {
    const url = new URL(
      typeof input === "string" ? input : input instanceof URL ? input.href : input.url,
    );
    const method = (init?.method ?? "GET").toUpperCase();
    const headers = new Headers(init?.headers);
    const raw = typeof init?.body === "string" ? init.body : undefined;
    const path = url.pathname.replace(/^\/open-delivery/, "");
    const body = raw && headers.get("content-type")?.includes("json") ? JSON.parse(raw) : undefined;
    this.calls.push({ method, path, body: body ?? raw, headers });

    const reply = (status: number, data?: unknown) =>
      new Response(data === undefined ? null : JSON.stringify(data), {
        status,
        headers: { "content-type": "application/json" },
      });

    const forcedList = this.forced[`${method} ${path}`];
    if (forcedList?.length) return reply(forcedList.shift()!);

    if (path === "/oauth/token") {
      this.tokenRequests += 1;
      const json = (headers.get("content-type") ?? "").includes("json");
      const fields = json
        ? (body as Record<string, string>)
        : Object.fromEntries(new URLSearchParams(raw));
      if ((this.options.tokenBody === "json") !== json) return reply(400, { error: "body" });
      if (fields.grant_type !== (this.options.tokenGrant ?? "client_credentials")) {
        return reply(400, { error: "unsupported_grant_type" });
      }
      if (
        fields.client_id !== (this.options.clientId ?? "cid") ||
        fields.client_secret !== (this.options.clientSecret ?? "csecret")
      ) {
        return reply(401, { error: "invalid_client" });
      }
      const token = `tok-${this.tokenRequests}`;
      this.issued.add(token);
      return reply(200, {
        access_token: token,
        token_type: "bearer",
        expires_in: this.options.tokenTtl ?? 3600,
      });
    }

    const token = headers.get("authorization")?.replace(/^Bearer /, "");
    if (!token || !this.issued.has(token)) return reply(401, { code: "unauthorized" });

    if (method === "GET" && path === "/v1/events:polling") {
      return this.events.length === 0 ? reply(204) : reply(200, this.events);
    }
    if (method === "POST" && path === "/v1/events/acknowledgment") {
      const list = body as { id: string; orderId: string; eventType: string }[];
      if (!Array.isArray(list) || list.length > 100) return reply(400);
      for (const item of list) {
        if (!this.events.some((e) => e.eventId === item.id)) return reply(404);
      }
      for (const item of list) this.acked.push(item.id);
      this.events = this.events.filter((e) => !list.some((i) => i.id === e.eventId));
      return reply(202);
    }
    const order = path.match(/^\/v1\/orders\/([^/]+)(?:\/([A-Za-z]+))?$/);
    if (order) {
      const [, id, action] = order;
      if (method === "GET" && !action) {
        const found = this.orders.get(id);
        return found ? reply(200, found) : reply(404);
      }
      if (method === "POST" && action) {
        if (!this.orders.has(id)) return reply(404);
        this.statusPosts.push({ orderId: id, action, body });
        return reply(202);
      }
    }
    return reply(404);
  };
}
