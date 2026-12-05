// Fake local do Logistic Service (Freemobi e Foody) para provar o contrato sem credencial nem sandbox.
// Só testes importam este arquivo; index.ts não. Segue Open Delivery v1.7.1, seção Logistics.
import { DELIVERY_EVENTS, type DeliveryEventType, type Json, price, signBody } from "./od.ts";

export interface FakeOptions {
  baseUrl: string; // ex.: https://freemobi.fake/v1
  clientId: string;
  clientSecret: string;
  merchantId: string; // enviado em X-App-MerchantId (= id da loja que mandamos em merchant.id)
  appId?: string;
  feeCents?: number;
  etaMinutes?: number;
  // Opcional: valida corpos recebidos e eventos enviados contra a spec (o teste injeta o validador).
  // As violações ficam em `violations`.
  validate?: (schema: string, value: unknown) => string[];
  // Entrega os webhooks assinados ao handler sob teste.
  deliver: (path: string, headers: Record<string, string>, body: string) => Promise<Response>;
}

export interface FakeCall {
  method: string;
  path: string;
  body: Json | null;
  authorization: string | null;
}

export class FakeLogisticService {
  down = false;
  rejectNextDelivery: number | null = null; // status HTTP síncrono (400/422) no próximo POST /delivery
  noVehicle = false;
  readonly calls: FakeCall[] = [];
  readonly violations: string[] = [];
  readonly tokens = new Set<string>();
  protected readonly deliveries = new Map<
    string,
    { deliveryId: string; events: Json[]; order: Json }
  >();
  private seq = 0;
  constructor(protected readonly o: FakeOptions) {}

  private check(schema: string, value: unknown): void {
    for (const v of this.o.validate?.(schema, value) ?? []) this.violations.push(`${schema}: ${v}`);
  }

  protected eta(at = Date.now()): Json {
    const mins = this.o.etaMinutes ?? 35;
    const iso = (m: number) => new Date(at + m * 60_000).toISOString();
    return {
      updateMethod: "OFFLINE",
      pickupEtaInMinutes: 10,
      pickupEtaDatetime: iso(10),
      deliveryEtaInMinutes: mins,
      deliveryEtaDatetime: iso(mins),
      maxDeliveryTime: iso(mins + 25),
    };
  }

  readonly fetch: typeof fetch = async (input, init) => {
    const url = new URL(
      typeof input === "string" ? input : input instanceof URL ? input.toString() : input.url,
    );
    const method = (init?.method ?? "GET").toUpperCase();
    const headers = new Headers(init?.headers);
    const raw = typeof init?.body === "string" ? init.body : "";
    const isForm = headers.get("content-type")?.includes("x-www-form-urlencoded");
    const body = raw && !isForm ? (JSON.parse(raw) as Json) : null;
    this.calls.push({
      method,
      path: url.pathname,
      body,
      authorization: headers.get("authorization"),
    });
    // Erros seguem o schema Error da spec (title + status, application/problem+json).
    const reply = (status: number, data?: unknown) => {
      const err = status >= 400;
      const payload = err
        ? { title: (data as { title?: string } | undefined)?.title ?? "error", status }
        : data;
      return new Response(payload === undefined ? null : JSON.stringify(payload), {
        status,
        headers: { "content-type": err ? "application/problem+json" : "application/json" },
      });
    };
    if (this.down) return reply(503, { title: "service unavailable" });

    if (url.pathname === "/oauth/token") {
      const form = new URLSearchParams(raw);
      this.check("TokenRequest", Object.fromEntries(form));
      if (
        form.get("client_id") !== this.o.clientId ||
        form.get("client_secret") !== this.o.clientSecret ||
        form.get("grant_type") !== "client_credentials"
      ) {
        return reply(401, { title: "invalid_client" });
      }
      const token = `fake-token-${++this.seq}`;
      this.tokens.add(token);
      return reply(200, this.tokenBody(token));
    }

    const base = new URL(this.o.baseUrl).pathname.replace(/\/$/, "");
    const path = url.pathname.startsWith(base) ? url.pathname.slice(base.length) : url.pathname;
    if (path === "/logistics/availability" && method === "POST") {
      this.check("DeliveryAvailabilityPrice", body);
      if (this.noVehicle) return reply(200, { vehicles: { availableVehicles: 0 } });
      return reply(200, this.availabilityBody());
    }

    const token = headers.get("authorization")?.replace(/^Bearer\s+/i, "") ?? "";
    if (!this.tokens.has(token)) return reply(401, { title: "unauthorized" });

    if (path === "/logistics/delivery" && method === "POST") {
      if (this.rejectNextDelivery) {
        const status = this.rejectNextDelivery;
        this.rejectNextDelivery = null;
        return reply(status, { title: "refused" });
      }
      this.check("DeliveryOrder", body);
      const order = body as Json;
      const deliveryId = `00000000-0000-4000-8000-${String(++this.seq).padStart(12, "0")}`;
      this.deliveries.set(String(order.orderId), { deliveryId, events: [], order });
      const eta = new Date(Date.now() + 120_000).toISOString();
      return reply(202, {
        deliveryId,
        event: "PENDING",
        completion: { estimate: eta, rejectAfter: eta },
      });
    }
    const m =
      /^\/logistics\/(readyForPickup|orderPicked|finishDelivery|handleProblem|cancel|delivery)\/([^/]+)$/.exec(
        path,
      );
    if (m) {
      const rec = this.deliveries.get(decodeURIComponent(m[2]));
      if (!rec) return reply(404, { title: "not found" });
      if (m[1] === "delivery" && method === "GET") {
        const details = {
          deliveryId: rec.deliveryId,
          orderId: rec.order.orderId,
          orderDisplayId: rec.order.orderDisplayId,
          merchant: rec.order.merchant,
          customerName: rec.order.customerName,
          events: rec.events,
        };
        this.check("DeliveryOrderDetails", details);
        return reply(200, details);
      }
      const schemaFor: Record<string, string> = {
        orderPicked: "DeliveryOrderPicked",
        finishDelivery: "DeliveryOrderFinish",
        handleProblem: "DeliveryHandleProblem",
        cancel: "DeliveryCancel",
      };
      if (schemaFor[m[1]]) this.check(schemaFor[m[1]], body);
      if (m[1] === "cancel") return reply(202, { additionalCharges: false });
      return reply(200);
    }
    return reply(404, { title: "unknown route" });
  };

  // Pontos que a Foody muda (ver FakeFoodyService).
  protected tokenBody(token: string): Json {
    return { access_token: token, token_type: "bearer", expires_in: 3600 };
  }
  protected availabilityBody(): Json {
    return {
      deliveryPrice: {
        price: price(this.o.feeCents ?? 890),
        pricingList: "NORMAL",
        additionalPricePercentual: 0,
      },
      vehicles: {
        availableVehicles: 3,
        vehiclesAvailable: { type: ["MOTORBIKE_BAG"], container: "THERMIC" },
      },
      ETAs: this.eta(),
    };
  }

  lastDeliveryBody(): Json | null {
    const c = [...this.calls]
      .reverse()
      .find((x) => x.path.endsWith("/logistics/delivery") && x.method === "POST");
    return c?.body ?? null;
  }

  deliveryIdFor(orderId: string): string {
    const rec = this.deliveries.get(orderId);
    if (!rec) throw new Error("fake: entrega desconhecida");
    return rec.deliveryId;
  }

  // Monta o corpo DeliveryOrderEvent do Logistic Service.
  eventBody(orderId: string, type: DeliveryEventType, extra: Json = {}, at = new Date()): Json {
    const rec = this.deliveries.get(orderId);
    if (!rec) throw new Error("fake: entrega desconhecida");
    const live = !["PENDING", "REJECTED", "CANCELLED"].includes(type);
    const body: Json = {
      deliveryId: rec.deliveryId,
      orderId,
      orderDisplayId: rec.order.orderDisplayId,
      merchant: rec.order.merchant,
      customerName: rec.order.customerName,
      event: {
        type,
        datetime: at.toISOString(),
        ...(type === "REJECTED"
          ? { rejectionInfo: { reason: "NO_DELIVERYPERSON_AVAILABLE" } }
          : {}),
      },
      ...(live
        ? {
            vehicle: { type: "MOTORBIKE_BAG", container: "THERMIC" },
            deliveryPrice: {
              price: price(this.o.feeCents ?? 890),
              pricingList: "NORMAL",
              additionalPricePercentual: 0,
            },
            eta: this.eta(at.getTime()),
            deliveryPerson: { id: "m-1", name: "Marcos Silva" },
            externalTrackingURL: "https://freemobi.fake/track/abc",
          }
        : {}),
      ...extra,
    };
    rec.events.push(body.event as Json);
    this.check("DeliveryOrderEvent", body);
    return body;
  }

  // Envia o webhook assinado (X-App-Signature = HMAC SHA256 hex do corpo, chave = client secret).
  async send(
    orderId: string,
    type: DeliveryEventType,
    extra: Json = {},
    opts: { at?: Date; secret?: string } = {},
  ): Promise<Response> {
    return await this.sendRaw(
      JSON.stringify(this.eventBody(orderId, type, extra, opts.at)),
      opts.secret,
    );
  }

  async sendRaw(raw: string, secret = this.o.clientSecret): Promise<Response> {
    return await this.o.deliver(
      "/deliveryUpdate",
      {
        "content-type": "application/json",
        "x-app-id": this.o.appId ?? "11111111-1111-4111-8111-111111111111",
        "x-app-merchantid": this.o.merchantId,
        "x-app-signature": await signBody(secret, raw),
      },
      raw,
    );
  }

  // Webhook do código de confirmação (POST /logistics/confirmationCode), mesma assinatura.
  async sendConfirmationCode(orderId: string, deliveryCode: string, secret = this.o.clientSecret) {
    const body = { orderId, deliveryCode };
    this.check("DeliveryConfirmationCode", body);
    const raw = JSON.stringify(body);
    return await this.o.deliver(
      "/logistics/confirmationCode",
      {
        "content-type": "application/json",
        "x-app-id": this.o.appId ?? "11111111-1111-4111-8111-111111111111",
        "x-app-merchantid": this.o.merchantId,
        "x-app-signature": await signBody(secret, raw),
      },
      raw,
    );
  }

  // Os 13 eventos da especificação na ordem do fluxo feliz (REJECTED e CANCELLED são desvios).
  static readonly HAPPY_PATH: DeliveryEventType[] = [
    "PENDING",
    "ACCEPTED",
    "PICKUP_ONGOING",
    "ARRIVED_AT_MERCHANT",
    "ORDER_PICKED",
    "DELIVERY_ONGOING",
    "ARRIVED_AT_CUSTOMER",
    "ORDER_DELIVERED",
    "RETURNING_TO_MERCHANT",
    "RETURNED_TO_MERCHANT",
    "DELIVERY_FINISHED",
  ];
  static readonly ALL: readonly DeliveryEventType[] = DELIVERY_EVENTS;
}

// Foody Delivery: mesmo contrato Open Delivery, com as particularidades da documentação pública
// (Open Delivery API e Hooks v1.3.0): taxa em orderDeliveryFee, expires_in fora do padrão (a validade real é
// 6 h), todas as rotas com Bearer, e hooks que exigem HTTP 200 (inclusive o payload de teste do gatilho).
// Sem sandbox da Foody, este fake é só o que o contrato publicado permite provar.
export interface FakeFoodyOptions extends FakeOptions {
  restaurantId: string; // id da loja na URL do gatilho
  hookToken: string; // token do gatilho da loja
}

export class FakeFoodyService extends FakeLogisticService {
  constructor(private readonly f: FakeFoodyOptions) {
    super(f);
  }

  protected override tokenBody(token: string): Json {
    // A doc mostra expires_in como epoch em ms; o cliente tem de limitar a 6 h por conta própria.
    return { access_token: token, token_type: "bearer", expires_in: Date.now() + 6 * 3600 * 1000 };
  }

  protected override availabilityBody(): Json {
    return {
      orderDeliveryFee: price(this.f.feeCents ?? 890),
      vehicles: { availableVehicles: 3, vehiclesAvailable: { type: ["MOTORBIKE_BAG"] } },
      ETAs: { deliveryEtaInMinutes: this.f.etaMinutes ?? 40 },
    };
  }

  // Gatilho Open Delivery da Foody: sem assinatura, autenticado pelo token configurado na URL (?token=).
  async sendHook(
    orderId: string,
    type: DeliveryEventType,
    opts: { token?: string; extra?: Json } = {},
  ): Promise<Response> {
    const raw = JSON.stringify(this.eventBody(orderId, type, opts.extra ?? {}));
    return await this.hookRaw(raw, opts.token);
  }

  async hookRaw(raw: string, token: string | undefined = this.f.hookToken): Promise<Response> {
    const query = token === undefined ? "" : `?token=${encodeURIComponent(token)}`;
    return await this.f.deliver(
      `/deliveryUpdate/${this.f.restaurantId}${query}`,
      { "content-type": "application/json" },
      raw,
    );
  }

  // Payload de teste que a Foody envia ao salvar o gatilho; tem de voltar 200.
  async sendHookTest(token?: string): Promise<Response> {
    return await this.hookRaw(JSON.stringify({ event: "hook_test" }), token);
  }
}
