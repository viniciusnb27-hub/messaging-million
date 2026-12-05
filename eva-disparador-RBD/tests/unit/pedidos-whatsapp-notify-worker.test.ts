import { describe, expect, it } from "vitest";
import {
  createNotifyWorker,
  type RpcClient,
  type WorkerDeps,
} from "../../supabase/functions/pedidos-whatsapp-notify-worker/core";

const DEV_A = "dddddddd-dddd-4ddd-8ddd-dddddddddddd";
const DEV_B = "eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee";

function item(n: number, device = DEV_A, kind = "received") {
  return {
    event_id: `00000000-0000-4000-8000-${String(n).padStart(12, "0")}`,
    order_id: "ffffffff-ffff-4fff-8fff-ffffffffffff",
    restaurant_id: "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa",
    empresa_id: "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb",
    device_id: device,
    kind,
    phone_e164: "+5581999991234",
    order_number: n,
    store_name: "Pizzaria",
    tracking_url: "https://x/pedido/t",
    customer_first_name: "Maria Souza",
  };
}

function setup(
  items: unknown[],
  over: Partial<WorkerDeps> = {},
  opts: { claimError?: boolean } = {},
) {
  const calls: Array<{ fn: string; args: Record<string, unknown> }> = [];
  const client: RpcClient = {
    rpc: async (fn, args) => {
      calls.push({ fn, args });
      if (fn === "whatsapp_notify_claim")
        return opts.claimError
          ? { data: null, error: { message: "x" } }
          : { data: items, error: null };
      return { data: null, error: null };
    },
  };
  let clock = 1_000_000;
  const sleeps: number[] = [];
  const sent: Array<{ deviceId: string; number: string; text: string; key: string }> = [];
  const deps: WorkerDeps = {
    enabled: true,
    authorize: async () => true,
    service: () => client,
    send: async (i) => {
      sent.push({ deviceId: i.deviceId, number: i.number, text: i.text, key: i.idempotencyKey });
    },
    now: () => clock,
    sleep: async (ms) => {
      sleeps.push(ms);
      clock += ms;
    },
    random: () => 0.5,
    ...over,
  };
  const handler = createNotifyWorker(deps);
  const run = () =>
    handler(
      new Request("https://eva.test/functions/v1/pedidos-whatsapp-notify-worker", {
        method: "POST",
      }),
    );
  const finishes = () => calls.filter((c) => c.fn === "whatsapp_notify_finish").map((c) => c.args);
  return { run, calls, sent, sleeps, finishes, advance: (ms: number) => (clock += ms) };
}

describe("pedidos-whatsapp-notify-worker", () => {
  it("flag desligada: 503 e nenhuma chamada", async () => {
    const t = setup([item(1)], { enabled: false });
    const res = await t.run();
    expect(res.status).toBe(503);
    expect(t.calls).toHaveLength(0);
  });

  it("sem credencial de serviço: 401 sem claim", async () => {
    const t = setup([item(1)], { authorize: async () => false });
    expect((await t.run()).status).toBe(401);
    expect(t.calls).toHaveLength(0);
  });

  it("purge no ciclo, claim, envio com chave de dedupe e finish ok", async () => {
    const t = setup([item(1)]);
    const body = await (await t.run()).json();
    expect(t.calls.map((c) => c.fn)).toEqual([
      "whatsapp_purge_expired",
      "whatsapp_notify_claim",
      "whatsapp_notify_finish",
    ]);
    expect(t.calls[1].args).toEqual({ p_limit: 20 });
    expect(t.sent[0].key).toBe("mpwa:00000000-0000-4000-8000-000000000001");
    expect(t.sent[0].number).toBe("5581999991234");
    expect(t.sent[0].text).toContain("Oi, Maria!");
    expect(t.sent[0].text).toContain("responda SAIR");
    expect(t.finishes()[0]).toMatchObject({ p_ok: true, p_error: null });
    expect(body).toMatchObject({ claimed: 1, sent: 1, failed: 0, purged: true });
  });

  it("erro de envio vira finish(false) só com código, sem telefone, nome ou texto", async () => {
    const t = setup([item(1)], {
      send: async () => {
        throw Object.assign(new Error("falha para +5581999991234 Maria: Oi, Maria!"), {
          code: "external_effect_disabled",
        });
      },
    });
    await t.run();
    const f = t.finishes()[0];
    expect(f.p_ok).toBe(false);
    expect(f.p_error).toBe("MP-WA-502-EXTERNAL_EFFECT_DISABLED");
    expect(String(f.p_error)).not.toMatch(/\d{6,}|Maria/);
  });

  it("erro sem código cai no código genérico", async () => {
    const t = setup([item(1)], {
      send: async () => {
        throw new Error("telefone 5581999991234");
      },
    });
    await t.run();
    expect(t.finishes()[0].p_error).toBe("MP-WA-500-SEND");
  });

  it("jitter de 2 a 6 s entre mensagens da mesma instância; instâncias distintas sem espera", async () => {
    const t = setup([item(1), item(2), item(3, DEV_B)], { random: () => 0 });
    await t.run();
    expect(t.sleeps).toEqual([2000]);
    const t2 = setup([item(1), item(2)], { random: () => 0.999 });
    await t2.run();
    expect(t2.sleeps[0]).toBeGreaterThanOrEqual(2000);
    expect(t2.sleeps[0]).toBeLessThanOrEqual(6000);
  });

  it("rate limit: no máximo 20 por minuto por instância; excedente espera a janela", async () => {
    const items = Array.from({ length: 22 }, (_, i) => item(i + 1));
    const stamps: number[] = [];
    let clock = 0;
    const t2 = setup(items, {
      random: () => 0,
      jitterMinMs: 100,
      jitterMaxMs: 100,
      budgetMs: 10 * 60_000,
      now: () => clock,
      sleep: async (ms) => {
        clock += ms;
      },
      send: async () => {
        stamps.push(clock);
      },
    });
    await t2.run();
    expect(stamps).toHaveLength(22);
    for (let i = 0; i + 20 < stamps.length; i++) {
      expect(stamps[i + 20] - stamps[i]).toBeGreaterThanOrEqual(60_000);
    }
  });

  it("sem tempo no orçamento, o excedente volta para retentativa em vez de estourar o limite", async () => {
    const items = Array.from({ length: 22 }, (_, i) => item(i + 1));
    const t = setup(items, {
      random: () => 0,
      jitterMinMs: 100,
      jitterMaxMs: 100,
      budgetMs: 30_000,
    });
    const body = await (await t.run()).json();
    expect(body.sent).toBe(20);
    expect(body.deferred).toBe(2);
    const deferred = t.finishes().filter((f) => f.p_error === "MP-WA-429-RATE_DEFERRED");
    expect(deferred).toHaveLength(2);
    expect(deferred.every((f) => f.p_ok === false)).toBe(true);
  });

  it("claim com erro: 503 e sem envio", async () => {
    const t = setup([], {}, { claimError: true });
    const res = await t.run();
    expect(res.status).toBe(503);
    expect(t.sent).toHaveLength(0);
  });

  it("on_the_way leva o rastreio do entregador e a ETA", async () => {
    const t = setup([
      {
        ...item(1, DEV_A, "on_the_way"),
        courier_tracking_url: "https://rastreio.exemplo.test/1",
        eta_minutes: 20,
      },
    ]);
    await t.run();
    expect(t.sent[0].text).toContain(
      "Acompanhe o entregador em tempo real: https://rastreio.exemplo.test/1",
    );
    expect(t.sent[0].text).toContain("Previsão de chegada: 20 min.");
  });

  it("courier_tracking com URL não https não envia e fecha como falha", async () => {
    const t = setup([
      { ...item(1, DEV_A, "courier_tracking"), courier_tracking_url: "http://a.test/1" },
    ]);
    await t.run();
    expect(t.sent).toHaveLength(0);
    expect(t.finishes()[0]).toMatchObject({ p_ok: false, p_error: "MP-WA-400-KIND" });
  });

  it("tipo desconhecido não envia e fecha como falha", async () => {
    const t = setup([item(1, DEV_A, "weird")]);
    await t.run();
    expect(t.sent).toHaveLength(0);
    expect(t.finishes()[0]).toMatchObject({ p_ok: false, p_error: "MP-WA-400-KIND" });
  });
});
