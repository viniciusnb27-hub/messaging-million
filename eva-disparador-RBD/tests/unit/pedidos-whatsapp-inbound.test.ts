import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";
import {
  handlePedidosInbound,
  type InboundDeps,
  type RpcClient,
} from "../../supabase/functions/_shared/pedidos-whatsapp-inbound";

const DEVICE = "cccccccc-cccc-4ccc-8ccc-cccccccccccc";
const STORE_CONN = {
  restaurant_id: "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa",
  status: "connected",
  bot_enabled: true,
  menu_reply_enabled: true,
  store_menu_url: "https://app.test/store/pizzaria",
};

function setup(conn: unknown, over: Partial<InboundDeps> = {}, claimRpc = false) {
  const calls: string[] = [];
  const replies: string[] = [];
  let clock = 0;
  const service: RpcClient = {
    rpc: async (fn) => {
      calls.push(fn);
      if (fn === "whatsapp_connection_for_device") return { data: conn, error: null };
      if (fn === "whatsapp_optout_confirm_claim") return { data: true, error: null };
      if (fn === "whatsapp_menu_reply_claim" && !claimRpc)
        return { data: null, error: { message: "function does not exist" } };
      return { data: null, error: null };
    },
  };
  const deps: InboundDeps = {
    enabled: true,
    service,
    reply: async (t) => {
      replies.push(t);
    },
    now: () => clock,
    memory: new Map(),
    ...over,
  };
  const run = (text: string, phone = "5581999991234") =>
    handlePedidosInbound(deps, { deviceId: DEVICE, contactNumber: phone, text });
  return { run, calls, replies, advance: (ms: number) => (clock += ms) };
}

describe("inbound MobiPedidos", () => {
  it("SAIR grava opt-out e confirma", async () => {
    const t = setup(STORE_CONN);
    expect(await t.run("  sair ")).toEqual({ handled: true, action: "opt_out" });
    expect(t.calls).toContain("whatsapp_opt_out");
    expect(t.replies).toHaveLength(1);
  });

  it("PARAR com acento/caixa também é opt-out", async () => {
    const t = setup(STORE_CONN);
    expect((await t.run("Párar")).handled).toBe(true);
    expect(t.calls).toContain("whatsapp_opt_out");
  });

  it("'oi' responde com o link do cardápio e encerra", async () => {
    const t = setup(STORE_CONN);
    expect(await t.run("oi")).toEqual({ handled: true, action: "menu_reply" });
    expect(t.replies).toEqual([
      "Olá! Faça seu pedido pelo nosso cardápio: https://app.test/store/pizzaria",
    ]);
  });

  it("no máximo uma vez a cada 12 h por contato", async () => {
    const t = setup(STORE_CONN);
    await t.run("oi");
    expect((await t.run("oi de novo")).handled).toBe(true);
    expect(t.replies).toHaveLength(1);
    t.advance(13 * 3600_000);
    await t.run("oi");
    expect(t.replies).toHaveLength(2);
    await t.run("oi", "5581888887777");
    expect(t.replies).toHaveLength(3);
  });

  it("usa a RPC de janela quando existe", async () => {
    const t = setup(STORE_CONN, {}, true);
    // RPC devolve null (não booleano): cai na memória, mas a RPC foi tentada
    await t.run("oi");
    expect(t.calls).toContain("whatsapp_menu_reply_claim");
  });

  it("menu_reply_enabled=false: não responde, mas encerra sem rodar o fluxo EVA", async () => {
    const t = setup({ ...STORE_CONN, menu_reply_enabled: false });
    expect(await t.run("oi")).toEqual({ handled: true, action: "ignored" });
    expect(t.replies).toHaveLength(0);
  });

  it("device SEM conexão de loja: intocado, sem nenhum efeito", async () => {
    for (const conn of [null, [], {}]) {
      const t = setup(conn);
      expect(await t.run("sair")).toEqual({ handled: false });
      expect(await t.run("oi")).toEqual({ handled: false });
      expect(t.calls.every((c) => c === "whatsapp_connection_for_device")).toBe(true);
      expect(t.replies).toHaveLength(0);
    }
  });

  it("flag desligada: nem consulta o banco", async () => {
    const t = setup(STORE_CONN, { enabled: false });
    expect(await t.run("sair")).toEqual({ handled: false });
    expect(t.calls).toHaveLength(0);
  });

  it("RPC de conexão com erro (migração ausente): fluxo atual intocado", async () => {
    const service: RpcClient = { rpc: async () => ({ data: null, error: { message: "nope" } }) };
    const t = setup(null, { service });
    expect(await t.run("oi")).toEqual({ handled: false });
    expect(t.replies).toHaveLength(0);
  });

  it("o gancho no uazapi-webhook vem antes do dispatchInboundMessage e atrás da flag", () => {
    const src = readFileSync("supabase/functions/uazapi-webhook/index.ts", "utf8");
    const hook = src.indexOf("handlePedidosInbound(");
    const dispatch = src.indexOf("await dispatchInboundMessage(");
    expect(hook).toBeGreaterThan(0);
    expect(hook).toBeLessThan(dispatch);
    expect(src).toContain('Deno.env.get("EVA_PEDIDOS_WHATSAPP_ENABLED") === "true"');
    expect(src.slice(src.lastIndexOf("if (pedidosWhatsappEnabled())", hook), hook)).toContain(
      "pedidosWhatsappEnabled",
    );
  });
});
