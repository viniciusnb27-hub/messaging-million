import { readFileSync } from "node:fs";
import { describe, expect, it, vi } from "vitest";
import {
  handlePedidosInbound,
  type InboundDeps,
  type RpcClient,
} from "../../supabase/functions/_shared/pedidos-whatsapp-inbound";
import {
  createPedidosReply,
  PEDIDOS_REPLY_TRANSACTIONAL,
} from "../../supabase/functions/_shared/pedidos-whatsapp-reply";
import {
  handleBilling,
  type BillingDependencies,
} from "../../supabase/functions/pedidos-ai-billing/core";

const DEVICE = "cccccccc-cccc-4ccc-8ccc-cccccccccccc";
const STORE = "b7200000-0000-4000-8000-000000000001";
const read = (p: string) => readFileSync(p, "utf8");

describe("(a) resposta do inbound pelo deliverTextMessage", () => {
  it("entrega com faixa transacional, auditoria e chave por mensagem + ordem", async () => {
    const deliver = vi.fn(async (..._args: unknown[]) => ({}));
    const reply = createPedidosReply({
      deliver: deliver as never,
      device: { id: DEVICE },
      contactNumber: "5581999991234",
      messageId: "MSG1",
    });
    await reply("um");
    await reply("dois");
    const first = deliver.mock.calls[0] as unknown as [Record<string, unknown>, string, string];
    const second = deliver.mock.calls[1] as unknown as [Record<string, unknown>];
    expect(first[1]).toBe("5581999991234");
    expect(first[2]).toBe("um");
    expect(first[0]).toMatchObject({
      source: "followup",
      persistMessage: false,
      transactional: PEDIDOS_REPLY_TRANSACTIONAL,
      idempotencyKey: `pedidos-inbound:${DEVICE}:MSG1:1`,
    });
    expect(second[0].idempotencyKey).toBe(`pedidos-inbound:${DEVICE}:MSG1:2`);
    expect(String(first[0].auditContent)).not.toContain("5581");
  });

  it("recusa da entrega (supressão, teste) sobe como erro", async () => {
    const reply = createPedidosReply({
      deliver: async () => {
        throw new Error("whatsapp_destination_not_allowed");
      },
      device: { id: DEVICE },
      contactNumber: "5581999991234",
      messageId: null,
    });
    await expect(reply("oi")).rejects.toThrow();
  });

  it("o webhook não usa mais sendText direto no gancho", () => {
    const src = read("supabase/functions/uazapi-webhook/index.ts");
    expect(src).not.toMatch(/import \{[^}]*\bsendText\b/);
    expect(src).toContain("deliverTextMessage");
    expect(src).toContain("createPedidosReply");
  });
});

describe("(b) confirmação de SAIR", () => {
  const conn = {
    restaurant_id: "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa",
    status: "connected",
    bot_enabled: true,
    menu_reply_enabled: true,
    store_menu_url: "https://app.test/store/x",
  };
  function setup(claimBehavior: "db" | "error" = "db") {
    const rpcs: string[] = [];
    const calls: Array<Record<string, unknown>> = [];
    const replies: string[] = [];
    // Emula a RPC: dedup por message_id e 1 confirmação por contato na janela de 24 h.
    const seen = new Set<string>();
    let confirmed = false;
    let clock = 0;
    const service: RpcClient = {
      rpc: async (fn, args) => {
        rpcs.push(fn);
        if (fn === "whatsapp_connection_for_device") return { data: conn, error: null };
        if (fn === "whatsapp_optout_confirm_claim") {
          calls.push(args);
          if (claimBehavior === "error") return { data: null, error: { message: "boom" } };
          const id = args.p_message_id as string | null;
          if (id) {
            if (seen.has(id)) return { data: false, error: null };
            seen.add(id);
          }
          if (confirmed && clock < 24 * 3_600_000) return { data: false, error: null };
          confirmed = true;
          clock = 0;
          return { data: true, error: null };
        }
        return { data: null, error: null };
      },
    };
    const deps: InboundDeps = {
      enabled: true,
      service,
      reply: async (t) => {
        replies.push(t);
      },
      memory: new Map(),
    };
    const sair = (messageId: string | null) =>
      handlePedidosInbound(deps, {
        deviceId: DEVICE,
        contactNumber: "5581999991234",
        text: "SAIR",
        messageId,
      });
    return { rpcs, calls, replies, sair, tick: (ms: number) => (clock += ms) };
  }

  it("a confirmação passa pela RPC do banco com device, telefone e id da mensagem", async () => {
    const s = setup();
    await s.sair("A");
    expect(s.calls[0]).toMatchObject({ p_device_id: DEVICE, p_message_id: "A" });
    expect(s.replies).toHaveLength(1);
  });

  it("mensagem repetida (mesmo id) não confirma de novo", async () => {
    const s = setup();
    await s.sair("A");
    await s.sair("A");
    expect(s.replies).toHaveLength(1);
  });

  it("1 confirmação por contato a cada 24 h, mesmo com ids novos; o opt-out sempre grava", async () => {
    const s = setup();
    for (const id of ["A", "B", "C"]) await s.sair(id);
    expect(s.replies).toHaveLength(1);
    expect(s.rpcs.filter((f) => f === "whatsapp_opt_out")).toHaveLength(3);
    s.tick(24 * 3_600_000 + 1);
    await s.sair("D");
    expect(s.replies).toHaveLength(2);
  });

  it("erro da RPC: não confirma (falha fechada) e o opt-out continua gravado", async () => {
    const s = setup("error");
    const out = await s.sair("A");
    expect(out).toEqual({ handled: true, action: "opt_out" });
    expect(s.replies).toHaveLength(0);
    expect(s.rpcs).toContain("whatsapp_opt_out");
  });
});

describe("(c) motivo do aviso de pedido", () => {
  it("o worker e as respostas do inbound usam pedido_mobipedidos (sistema é aviso interno; flow_crm tem janela e 2/dia)", () => {
    const src = read("supabase/functions/pedidos-whatsapp-notify-worker/index.ts");
    expect(src).toContain('reason: "pedido_mobipedidos"');
    expect(src).not.toContain('reason: "sistema"');
  });
});

describe("(d) cancelamento com a flag de cobrança desligada", () => {
  const deps = (): BillingDependencies => ({
    enabled: false,
    status: vi.fn(async () => ({ modules: [] })),
    trial: vi.fn(async () => ({})),
    subscribe: vi.fn(async () => ({ httpStatus: 200, body: {} })),
    cancelModule: vi.fn(async () => ({
      modules: ["MOBIPEDIDOS_IA"],
      trials_ended: 1,
      subscription_keys: [],
    })),
    cancelSubscription: vi.fn(async () => ({ httpStatus: 200, body: {} })),
    newIdempotencyKey: () => "b7800000-0000-4000-8000-0000000000ff",
  });
  const post = (route: "trial" | "subscribe" | "cancel") => ({
    method: "POST",
    route,
    queryRestaurantId: null,
    body: { restaurant_id: STORE, module_code: "MOBIPEDIDOS_IA" },
  });

  it("cancel e status funcionam; trial e subscribe seguem em 503", async () => {
    const d = deps();
    expect((await handleBilling(d, post("cancel"))).httpStatus).toBe(200);
    expect(d.cancelModule).toHaveBeenCalled();
    const status = await handleBilling(d, {
      method: "GET",
      route: "status",
      queryRestaurantId: STORE,
      body: null,
    });
    expect(status.httpStatus).toBe(200);
    for (const r of ["trial", "subscribe"] as const) {
      await expect(handleBilling(d, post(r))).rejects.toMatchObject({ httpStatus: 503 });
    }
    expect(d.trial).not.toHaveBeenCalled();
    expect(d.subscribe).not.toHaveBeenCalled();
  });

  it("a função não barra tudo antes do roteamento", () => {
    expect(read("supabase/functions/pedidos-ai-billing/index.ts")).not.toMatch(
      /if \(!enabled\) throw/,
    );
  });
});

describe("(e) 2ª rodada: quem escreveu para a loja e confirmação do SAIR", () => {
  const conn = {
    restaurant_id: "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa",
    status: "connected",
    bot_enabled: true,
    menu_reply_enabled: true,
    store_menu_url: "https://app.test/store/x",
  };
  function setup(touch: "ok" | "error" = "ok") {
    const rpcs: Array<{ fn: string; args: Record<string, unknown> }> = [];
    const order: string[] = [];
    const service: RpcClient = {
      rpc: async (fn, args) => {
        rpcs.push({ fn, args });
        order.push(fn);
        if (fn === "whatsapp_connection_for_device") return { data: conn, error: null };
        if (fn === "whatsapp_inbound_touch")
          return touch === "ok"
            ? { data: true, error: null }
            : { data: null, error: { message: "boom" } };
        if (fn === "whatsapp_optout_confirm_claim") return { data: true, error: null };
        if (fn === "whatsapp_menu_reply_claim") return { data: true, error: null };
        return { data: null, error: null };
      },
    };
    const replies: string[] = [];
    const deps: InboundDeps = {
      enabled: true,
      service,
      reply: async (t) => {
        order.push("reply");
        replies.push(t);
      },
      memory: new Map(),
    };
    const send = (text: string) =>
      handlePedidosInbound(deps, {
        deviceId: DEVICE,
        contactNumber: "5581999991234",
        text,
        messageId: "M1",
      });
    return { rpcs, order, replies, send };
  }

  it("toda mensagem recebida em chip de loja registra o contato antes de qualquer resposta", async () => {
    const s = setup();
    await s.send("oi");
    const touch = s.rpcs.find((r) => r.fn === "whatsapp_inbound_touch")!;
    expect(touch.args).toEqual({ p_device_id: DEVICE, p_phone_e164: "+5581999991234" });
    expect(s.order.indexOf("whatsapp_inbound_touch")).toBeLessThan(s.order.indexOf("reply"));
  });

  it("falha no registro não bloqueia a resposta (o contato só cai no limite menor)", async () => {
    const s = setup("error");
    expect(await s.send("oi")).toEqual({ handled: true, action: "menu_reply" });
    expect(s.replies).toHaveLength(1);
  });

  it("depois do SAIR, o contato escreve oi: o menu responde (o opt-out só barra envio proativo)", async () => {
    const s = setup();
    await s.send("SAIR");
    expect(await s.send("oi")).toEqual({ handled: true, action: "menu_reply" });
    expect(s.replies).toHaveLength(2);
    // O "oi" também registra o inbound, que libera a resposta na faixa.
    expect(s.rpcs.filter((r) => r.fn === "whatsapp_inbound_touch")).toHaveLength(2);
  });

  it("depois do SAIR, o contato escreve oi: a IA responde", async () => {
    const s = setup();
    const aiCalls: string[] = [];
    const deps: InboundDeps = {
      enabled: true,
      service: {
        rpc: async (fn) =>
          fn === "whatsapp_connection_for_device"
            ? { data: conn, error: null }
            : fn === "whatsapp_optout_confirm_claim"
              ? { data: true, error: null }
              : { data: null, error: null },
      },
      reply: async (t) => {
        s.replies.push(t);
      },
      ai: {
        enabled: true,
        handle: async (input) => {
          aiCalls.push(input.text);
          return { taken: true, action: "ai" };
        },
      },
    };
    const input = { deviceId: DEVICE, contactNumber: "5581999991234", messageId: null };
    expect(await handlePedidosInbound(deps, { ...input, text: "SAIR" })).toEqual({
      handled: true,
      action: "opt_out",
    });
    expect(await handlePedidosInbound(deps, { ...input, text: "oi" })).toEqual({
      handled: true,
      action: "ai",
    });
    expect(aiCalls).toEqual(["oi"]);
  });

  it("a faixa só deixa resposta passar com inbound recente e chave da resposta do inbound", () => {
    const mig = read("supabase/migrations/20261112200000_eva_pedidos_whatsapp_limites_banco.sql");
    expect(mig).toContain("v_inbound_recent and (p_outbox_id is null or exists (");
    expect(mig).toContain("o.device_id = p_device_id");
  });

  it("SAIR: grava o opt-out, faz o claim e só então manda a única confirmação", async () => {
    const s = setup();
    expect(await s.send("SAIR")).toEqual({ handled: true, action: "opt_out" });
    expect(s.order).toEqual([
      "whatsapp_connection_for_device",
      "whatsapp_inbound_touch",
      "whatsapp_opt_out",
      "whatsapp_optout_confirm_claim",
      "reply",
    ]);
  });

  it("a faixa confere o SAIR da loja e só a resposta do inbound pode usar a exceção da confirmação", () => {
    const mig = read("supabase/migrations/20261112200000_eva_pedidos_whatsapp_limites_banco.sql");
    expect(mig).toContain("pedidos_private.whatsapp_opt_outs");
    expect(mig).toContain("escape_used_at");
    // A chave da resposta do inbound tem o prefixo que a migration aceita na exceção.
    expect(mig).toContain("'pedidos-inbound:' || p_device_id::text || ':%'");
    expect(read("supabase/functions/_shared/pedidos-whatsapp-reply.ts")).toContain(
      "`pedidos-inbound:${opts.device.id}:${opts.messageId}:${seq}`",
    );
  });

  it("o limite frio por pedido acha o pedido pela chave do worker de avisos (mpwa:<event_id>)", () => {
    const mig = read("supabase/migrations/20261112200000_eva_pedidos_whatsapp_limites_banco.sql");
    expect(mig).toContain("^mpwa:[0-9a-f-]{36}$");
    expect(read("supabase/functions/pedidos-whatsapp-notify-worker/core.ts")).toContain(
      "idempotencyKey: `mpwa:${item.event_id}`",
    );
  });

  it("a confirmação do SAIR usa a chave pedidos-inbound do chip", async () => {
    const keys: Array<string | null> = [];
    const reply = createPedidosReply({
      deliver: async (ctx) => {
        keys.push(ctx.idempotencyKey);
      },
      device: { id: DEVICE },
      contactNumber: "5581999991234",
      messageId: "SAIR-1",
    });
    await reply("ok");
    expect(keys).toEqual([`pedidos-inbound:${DEVICE}:SAIR-1:1`]);
  });
});
