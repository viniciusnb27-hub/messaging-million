// Prova a edge pedidos-logistics contra um Logistic Service simulado fiel à spec Open Delivery v1.7.1
// (fixture extraído de openapi.yaml). Sem rede externa: o simulador é o fake.ts + validador de schema.
import { describe, expect, it } from "vitest";
import {
  createLogisticsHandler,
  createMemoryLimiter,
  type LogisticsDeps,
  type RpcClient,
  type RpcResult,
} from "../../supabase/functions/pedidos-logistics/core";
import { FakeLogisticService } from "../../supabase/functions/pedidos-logistics/fake";
import {
  buildAvailabilityRequest,
  buildDeliveryOrder,
  DELIVERY_EVENTS,
  expectedConfirmationCode,
  OdClient,
  parseAvailability,
  type AttemptContext,
} from "../../supabase/functions/pedidos-logistics/od";
import { validateDeliveryEvent, validateOd } from "./helpers/od-spec";

const BASE = "https://freemobi.fake/v1";
const TOKEN_URL = "https://freemobi.fake/oauth/token";
const FN = "https://eva.example.test/functions/v1/pedidos-logistics";
const STORE = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa";
const ORDER = "cccccccc-cccc-4ccc-8ccc-cccccccccccc";
const SECRET = "secret-a-super-long-0001";

const ok = (data: unknown): RpcResult => ({ data, error: null });
const profile = {
  pickup_address: {
    street: "Rua A",
    number: "10",
    district: "Centro",
    city: "Recife",
    state: "pe",
    postal_code: "50000000",
  },
  pickup_instructions: "Balcão",
  vehicle_types: ["MOTORBIKE_BAG"],
  container: "THERMIC",
  container_size: "MEDIUM",
  default_weight_grams: 1500,
  pickup_limit_minutes: 20,
  delivery_limit_minutes: 60,
  return_to_merchant: false,
  can_combine: false,
  additional_price_percentual: 0,
};
const ctx = (payment = "cash"): AttemptContext => ({
  dispatch_id: "dddddddd-dddd-4ddd-8ddd-dddddddddddd",
  attempt_no: 1,
  restaurant_id: STORE,
  order: {
    id: ORDER,
    number: "1042",
    created_at: "2026-11-06T15:00:00Z",
    total_cents: 5890,
    delivery_fee_cents: 890,
    payment_method: payment,
    payment_status: payment === "cash" ? "pending" : "paid",
    customer_name: "Maria",
    notes: "sem cebola",
    delivery_address: {
      postal_code: "50030-000",
      street: "Rua B",
      number: "99",
      neighborhood: "Boa Vista",
      city: "Recife",
      state: "PE",
      complement: "ap 2",
    },
  },
  phone: "11987654321",
  items: [{ name: "Pizza", quantity: 2 }],
  merchant: { id: STORE, name: "Pizzaria" },
  profile,
});

function sim(confirmationRequired = true) {
  const applied: unknown[] = [];
  const service: RpcClient = {
    rpc: async (fn, args) => {
      if (fn === "od_service_restaurant_for_webhook")
        return ok(
          args.p_merchant_id === STORE
            ? { found: true, restaurant_id: STORE, client_secret: SECRET }
            : { found: false },
        );
      if (fn === "od_service_apply_event") {
        applied.push(args.p_event);
        return ok({ duplicate: false, applied: true });
      }
      if (fn === "od_service_note_confirmation_code")
        return ok({ confirmation_code_required: confirmationRequired });
      return ok(null);
    },
  };
  const ref: { handle?: (r: Request) => Promise<Response> } = {};
  const fake = new FakeLogisticService({
    baseUrl: BASE,
    clientId: "cid",
    clientSecret: SECRET,
    merchantId: STORE,
    validate: validateOd,
    deliver: (path, headers, body) =>
      ref.handle!(new Request(`${FN}${path}`, { method: "POST", headers, body })),
  });
  const deps: LogisticsDeps = {
    enabled: true,
    service: () => service,
    user: () => service,
    fetchFn: fake.fetch,
    baseUrl: BASE,
    allowedOrigins: [],
    sweepSecret: "s",
    quoteLimiter: createMemoryLimiter(100, 60_000),
    quoteSlugLimiter: createMemoryLimiter(100, 60_000),
    log: () => undefined,
  };
  ref.handle = createLogisticsHandler(deps);
  const client = (secret = SECRET) =>
    new OdClient(
      {
        restaurantId: STORE,
        baseUrl: BASE,
        tokenUrl: TOKEN_URL,
        credentials: { clientId: "cid", clientSecret: secret },
        fetchFn: fake.fetch,
      },
      {},
    );
  return { fake, applied, client };
}

describe("simulador Logistic Service: o que enviamos confere com a spec", () => {
  it("token, availability, delivery, cancel, handleProblem, orderPicked e finishDelivery", async () => {
    const { fake, client } = sim();
    const c = client();
    const avail = await c.availability(
      buildAvailabilityRequest({
        merchant: { id: STORE, name: "Pizzaria" },
        profile: profile as never,
        deliveryAddress: {
          postal_code: "50030000",
          street: "Rua B",
          number: "99",
          city: "Recife",
          state: "PE",
          neighborhood: "Boa Vista",
        },
        subtotalCents: 5000,
        onlinePayment: false,
        now: new Date("2026-11-06T15:00:00Z"),
      }),
    );
    expect(validateOd("DeliveryAvailabilityPriceResponse", avail.data)).toEqual([]);
    for (const pay of ["cash", "pix"]) {
      const res = await c.newDelivery(buildDeliveryOrder(ctx(pay)));
      expect(res.status).toBe(202);
      expect(validateOd("DeliveryOrderResponse", res.data)).toEqual([]);
    }
    await c.orderPicked(ORDER);
    await c.finishDelivery(ORDER, { finishDate: "2026-11-06T16:00:00Z" });
    await c.handleProblem(ORDER, {
      reason: "NOBODY_TO_RECEIVE",
      action: "RETURN_TO_STORE",
      message: "x",
    });
    const cancel = await c.cancel(ORDER, {
      reason: "CONSUMER_CANCELLATION_REQUESTED",
      action: "CANCEL_DELIVERY",
    });
    expect(validateOd("DeliveryCancelResponse", cancel.data)).toEqual([]);
    const details = await c.details(ORDER);
    expect(validateOd("DeliveryOrderDetails", details.data)).toEqual([]);
    expect(fake.violations).toEqual([]);
    expect(fake.calls.filter((x) => x.path === "/oauth/token")).toHaveLength(1);
  });

  it("o simulador pega corpo fora da spec (a checagem morde)", async () => {
    const { fake, client } = sim();
    await client().newDelivery({ orderId: "nao-uuid", merchant: { id: STORE } });
    expect(fake.violations.length).toBeGreaterThan(0);
  });
});

describe("simulador: aceitamos as respostas e webhooks da spec", () => {
  it("parseAvailability lê a resposta completa da spec", async () => {
    const { fake, client } = sim();
    const r = await client().availability({});
    expect(parseAvailability(r.data)).toEqual({
      feeCents: 890,
      etaMinutes: 35,
      vehicle: "MOTORBIKE_BAG",
    });
    fake.noVehicle = true;
    expect(parseAvailability((await client().availability({})).data)).toBeNull();
  });

  it("13 eventos: corpo conforme a spec e ack 200 vazio", async () => {
    const { fake, applied, client } = sim();
    await client().newDelivery(buildDeliveryOrder(ctx()));
    for (const type of DELIVERY_EVENTS) {
      const body = fake.eventBody(ORDER, type);
      expect(validateDeliveryEvent(body as Record<string, any>), type).toEqual([]);
      const res = await fake.sendRaw(JSON.stringify(body));
      expect(res.status, type).toBe(200);
      expect(await res.text(), type).toBe("");
    }
    expect(applied).toHaveLength(13);
    expect(fake.violations).toEqual([]);
  });

  it("rejeição com rejectionInfo e cancelamento chegam e viram evento", async () => {
    const { fake, applied, client } = sim();
    await client().newDelivery(buildDeliveryOrder(ctx()));
    expect((await fake.send(ORDER, "REJECTED")).status).toBe(200);
    const problem = [
      {
        reason: "OTHER",
        datetime: "2026-11-06T15:00:00Z",
        canFinishDeliver: false,
        needMerchantAction: false,
      },
    ];
    expect((await fake.send(ORDER, "CANCELLED", { problem })).status).toBe(200);
    expect(applied.map((e: any) => e.event.type)).toEqual(["REJECTED", "CANCELLED"]);
    expect(fake.violations).toEqual([]);
  });

  it("assinatura inválida: 403 no formato Error da spec e nada aplicado", async () => {
    const { fake, applied, client } = sim();
    await client().newDelivery(buildDeliveryOrder(ctx()));
    const res = await fake.send(ORDER, "ACCEPTED", {}, { secret: "errada" });
    expect(res.status).toBe(403);
    const err = await res.json();
    expect(typeof err.title).toBe("string");
    expect(err.status).toBe(403);
    expect(applied).toHaveLength(0);
  });

  it("confirmationCode: certo 200 com corpo da spec; errado 400 com title; assinatura ruim 403", async () => {
    const { fake, client } = sim();
    await client().newDelivery(buildDeliveryOrder(ctx()));
    const good = await fake.sendConfirmationCode(
      ORDER,
      await expectedConfirmationCode(SECRET, ORDER),
    );
    expect(good.status).toBe(200);
    expect(validateOd("DeliveryConfirmationCode", await good.json())).toEqual([]);
    const bad = await fake.sendConfirmationCode(ORDER, "0000x");
    expect(bad.status).toBe(400);
    expect(typeof (await bad.json()).title).toBe("string");
    expect((await fake.sendConfirmationCode(ORDER, "1234", "errada")).status).toBe(403);
  });
});

describe("simulador: falhas", () => {
  it("401 com token vencido renova uma vez e a chamada passa", async () => {
    const { fake, client } = sim();
    const c = client();
    await c.newDelivery(buildDeliveryOrder(ctx()));
    fake.tokens.clear();
    const d = await c.details(ORDER);
    expect(validateOd("DeliveryOrderDetails", d.data)).toEqual([]);
    expect(fake.calls.filter((x) => x.path === "/oauth/token")).toHaveLength(2);
  });

  it("credencial errada: auth; 422 rejected; 400 invalid; 503 unavailable", async () => {
    const { fake, client } = sim();
    await expect(client("errado").newDelivery({})).rejects.toMatchObject({ kind: "auth" });
    const c = client();
    fake.rejectNextDelivery = 422;
    await expect(c.newDelivery(buildDeliveryOrder(ctx()))).rejects.toMatchObject({
      kind: "rejected",
      status: 422,
    });
    fake.rejectNextDelivery = 400;
    await expect(c.newDelivery(buildDeliveryOrder(ctx()))).rejects.toMatchObject({
      kind: "invalid",
      status: 400,
    });
    fake.down = true;
    await expect(c.availability({})).rejects.toMatchObject({ kind: "unavailable", status: 503 });
  });

  it("entrega desconhecida: 404", async () => {
    const { client } = sim();
    await expect(client().details("11111111-1111-4111-8111-111111111111")).rejects.toMatchObject({
      kind: "not_found",
    });
  });
});
