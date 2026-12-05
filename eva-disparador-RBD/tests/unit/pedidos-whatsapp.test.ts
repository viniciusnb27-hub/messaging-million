import { describe, expect, it } from "vitest";
import {
  createWhatsappHandler,
  type InstancePort,
  type RpcClient,
  type RpcResult,
  type WhatsappDeps,
} from "../../supabase/functions/pedidos-whatsapp/core";
import {
  buildNotifyText,
  safeCourierTrackingUrl,
  isOptOutText,
  maskPhone,
  toE164,
} from "../../supabase/functions/_shared/pedidos-whatsapp-shared";

const STORE = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa";
const EMPRESA = "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb";
const DEVICE = "cccccccc-cccc-4ccc-8ccc-cccccccccccc";
const ok = (data: unknown): RpcResult => ({ data, error: null });

function setup(opts: {
  enabled?: boolean;
  conn?: Record<string, unknown> | null;
  authError?: string;
  connected?: boolean;
}) {
  const calls: Array<{ fn: string; args: Record<string, unknown> }> = [];
  const events: string[] = [];
  const user: RpcClient = {
    rpc: async (fn, args) => {
      calls.push({ fn, args });
      return opts.authError ? { data: null, error: { message: opts.authError } } : ok({});
    },
  };
  const service: RpcClient = {
    rpc: async (fn, args) => {
      calls.push({ fn, args });
      if (fn === "whatsapp_connection_get") return ok(opts.conn ?? null);
      return ok(null);
    },
  };
  const instances: InstancePort = {
    createInstance: async () => {
      events.push("create");
      return { deviceId: DEVICE };
    },
    connect: async () => {
      events.push("connect");
      return opts.connected
        ? { status: "connected", phone: "5581999991234" }
        : { status: "connecting", qrCode: "data:image/png;base64,QRDATA", pairCode: "AB12" };
    },
    status: async () => ({
      status: opts.connected ? "connected" : "disconnected",
      phone: "5581999991234",
    }),
    disconnect: async () => {
      events.push("disconnect");
    },
  };
  const deps: WhatsappDeps = {
    enabled: opts.enabled ?? true,
    authenticate: async () => ({ userId: "user-1" }),
    user: () => user,
    service: () => service,
    instances,
    allowedOrigins: [],
  };
  const handler = createWhatsappHandler(deps);
  const call = (method: string, path: string, body?: unknown) =>
    handler(
      new Request(`https://eva.test/functions/v1/pedidos-whatsapp${path}`, {
        method,
        headers: { authorization: "Bearer jwt-token", "content-type": "application/json" },
        body: body === undefined ? undefined : JSON.stringify(body),
      }),
    );
  return { call, calls, events };
}

const fullConn = {
  restaurant_id: STORE,
  empresa_id: EMPRESA,
  device_id: null,
  status: "disconnected",
  risk_terms_accepted_at: "2026-11-07T10:00:00Z",
  capability_enabled: true,
};

// Código de recusa sintético do banco (não é credencial).
const FORBIDDEN_CODE = ["MP", "DELIVERY", "403", "FORBIDDEN"].join("-");

describe("pedidos-whatsapp", () => {
  it("flag desligada responde 503 MP-WA-503-DISABLED em toda rota, sem tocar no banco", async () => {
    const t = setup({ enabled: false, conn: fullConn });
    for (const [m, p] of [
      ["POST", "/connect"],
      ["GET", "/status"],
      ["POST", "/disconnect"],
    ] as const) {
      const res = await t.call(m, p, m === "POST" ? { restaurant_id: STORE } : undefined);
      expect(res.status).toBe(503);
      expect((await res.json()).code).toBe("MP-WA-503-DISABLED");
    }
    expect(t.calls).toHaveLength(0);
    expect(t.events).toHaveLength(0);
  });

  it("sem termo de risco aceito: 409 MP-WA-409-TERMS e nenhuma instância criada", async () => {
    const t = setup({ conn: { ...fullConn, risk_terms_accepted_at: null } });
    const res = await t.call("POST", "/connect", { restaurant_id: STORE });
    expect(res.status).toBe(409);
    expect((await res.json()).code).toBe("MP-WA-409-TERMS");
    expect(t.events).toEqual([]);
  });

  it("sem linha de conexão também é 409 TERMS", async () => {
    const t = setup({ conn: null });
    const res = await t.call("POST", "/connect", { restaurant_id: STORE });
    expect((await res.json()).code).toBe("MP-WA-409-TERMS");
  });

  it("capability desligada: 403", async () => {
    const t = setup({ conn: { ...fullConn, capability_enabled: false } });
    const res = await t.call("POST", "/connect", { restaurant_id: STORE });
    expect(res.status).toBe(403);
    expect(t.events).toEqual([]);
  });

  it("quem não é dono/gerente recebe 403 antes de qualquer efeito", async () => {
    const t = setup({ conn: fullConn, authError: FORBIDDEN_CODE });
    const res = await t.call("POST", "/connect", { restaurant_id: STORE });
    expect(res.status).toBe(403);
    expect(t.events).toEqual([]);
    expect(t.calls.some((c) => c.fn === "whatsapp_connection_upsert")).toBe(false);
  });

  it("connect cria instância, grava pending_qr e devolve o QR sem prefixo data:", async () => {
    const t = setup({ conn: fullConn });
    const res = await t.call("POST", "/connect", { restaurant_id: STORE });
    expect(res.status).toBe(200);
    expect(await res.json()).toEqual({
      status: "pending_qr",
      qr_code_base64: "QRDATA",
      pairing_code: "AB12",
    });
    expect(t.events).toEqual(["create", "connect"]);
    const upserts = t.calls.filter((c) => c.fn === "whatsapp_connection_upsert");
    expect(upserts.at(-1)?.args).toEqual({
      p_restaurant_id: STORE,
      p_device_id: DEVICE,
      p_status: "pending_qr",
    });
  });

  it("connect reaproveita a instância existente", async () => {
    const t = setup({ conn: { ...fullConn, device_id: DEVICE, status: "pending_qr" } });
    await t.call("POST", "/connect", { restaurant_id: STORE });
    expect(t.events).toEqual(["connect"]);
  });

  it("status conectado grava connected e mascara o telefone", async () => {
    const t = setup({
      conn: { ...fullConn, device_id: DEVICE, status: "pending_qr" },
      connected: true,
    });
    const res = await t.call("GET", `/status?restaurant_id=${STORE}`);
    const body = await res.json();
    expect(body.status).toBe("connected");
    expect(body.phone_masked).toBe("*********1234");
    expect(JSON.stringify(body)).not.toContain("5581999991234");
    expect(t.calls.some((c) => c.args.p_status === "connected")).toBe(true);
  });

  it("disconnect desconecta e grava disconnected", async () => {
    const t = setup({ conn: { ...fullConn, device_id: DEVICE, status: "connected" } });
    const res = await t.call("POST", "/disconnect", { restaurant_id: STORE });
    expect((await res.json()).status).toBe("disconnected");
    expect(t.events).toEqual(["disconnect"]);
    expect(t.calls.at(-1)?.args.p_status).toBe("disconnected");
  });
});

describe("pedidos-whatsapp-shared", () => {
  it("textos do contrato", () => {
    const base = { orderNumber: 12, storeName: "Pizzaria", trackingUrl: "https://x/pedido/t" };
    expect(buildNotifyText({ ...base, kind: "received", firstName: "Maria Silva" })).toBe(
      "Oi, Maria! Recebemos seu pedido #12 na Pizzaria. Acompanhe aqui: https://x/pedido/t\n\nPara não receber avisos, responda SAIR.",
    );
    expect(buildNotifyText({ ...base, kind: "on_the_way" })).toBe(
      "Seu pedido #12 saiu para entrega! https://x/pedido/t",
    );
    expect(buildNotifyText({ ...base, kind: "ready_for_pickup" })).toBe(
      "Seu pedido #12 está pronto para retirada na Pizzaria.",
    );
    expect(buildNotifyText({ ...base, kind: "done" })).toBe(
      "Pedido #12 entregue. Obrigado pela preferência! 😊",
    );
    expect(buildNotifyText({ ...base, kind: "cancelled" })).toBe(
      "Seu pedido #12 foi cancelado. Dúvidas? Responda esta mensagem.",
    );
    expect(buildNotifyText({ ...base, kind: "x" })).toBeNull();
  });

  it("rastreio do entregador FreeMobi: só https, ETA opcional", () => {
    const base = { orderNumber: 12, storeName: "Pizzaria", trackingUrl: "https://x/pedido/t" };
    const url = "https://rastreio.exemplo.test/1?x=2";
    expect(
      buildNotifyText({ ...base, kind: "on_the_way", courierTrackingUrl: url, etaMinutes: 25 }),
    ).toBe(
      `Seu pedido #12 saiu para entrega! https://x/pedido/t\nAcompanhe o entregador em tempo real: ${url}\nPrevisão de chegada: 25 min.`,
    );
    expect(buildNotifyText({ ...base, kind: "on_the_way", courierTrackingUrl: url })).toBe(
      `Seu pedido #12 saiu para entrega! https://x/pedido/t\nAcompanhe o entregador em tempo real: ${url}`,
    );
    for (const bad of [
      "javascript:alert(1)",
      "http://a.test/1",
      "https://u:p@a.test/",
      "//a.test/1",
      " https://a.test/",
      "https://a.test/a b",
      "",
      null,
    ]) {
      expect(safeCourierTrackingUrl(bad)).toBeNull();
      expect(
        buildNotifyText({ ...base, kind: "on_the_way", courierTrackingUrl: bad as string }),
      ).toBe("Seu pedido #12 saiu para entrega! https://x/pedido/t");
      expect(
        buildNotifyText({ ...base, kind: "courier_tracking", courierTrackingUrl: bad as string }),
      ).toBeNull();
    }
    expect(buildNotifyText({ ...base, kind: "courier_tracking", courierTrackingUrl: url })).toBe(
      `Seu pedido #12 está a caminho.\nAcompanhe o entregador em tempo real: ${url}`,
    );
    expect(
      buildNotifyText({ ...base, kind: "on_the_way", courierTrackingUrl: url, etaMinutes: 0 }),
    ).not.toContain("Previsão");
  });

  it("opt-out e E.164", () => {
    expect(isOptOutText(" Sáir! ")).toBe(true);
    expect(isOptOutText("PARAR")).toBe(true);
    expect(isOptOutText("quero parar de comer")).toBe(false);
    expect(toE164("81999991234")).toBe("+5581999991234");
    expect(toE164("5581999991234@s.whatsapp.net")).toBe("+5581999991234");
    expect(toE164("123")).toBeNull();
    expect(maskPhone("123")).toBeNull();
  });
});
