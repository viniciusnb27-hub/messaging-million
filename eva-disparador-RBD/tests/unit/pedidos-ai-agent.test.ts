import { describe, expect, it } from "vitest";
import {
  AI_DEFAULT_HANDOFF,
  AI_TEXT_ONLY_REPLY,
  buildStablePrompt,
  createAiHook,
  extractPricesCents,
  formatBRL,
  type AiDeps,
  type AiUsageEvent,
  type CompactMenu,
} from "../../supabase/functions/_shared/pedidos-ai-agent";
import { handlePedidosInbound } from "../../supabase/functions/_shared/pedidos-whatsapp-inbound";

const DEVICE = "cccccccc-cccc-4ccc-8ccc-cccccccccccc";
const REST = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa";
const PIZZA = "11111111-1111-4111-8111-111111111111";
const REFRI = "22222222-2222-4222-8222-222222222222";
const BORDA = "33333333-3333-4333-8333-333333333333";
const ZONE = "44444444-4444-4444-8444-444444444444";
const PHONE_RAW = "5581999991234";

function makeMenu(over: Partial<CompactMenu> = {}, store: Record<string, unknown> = {}) {
  return {
    etag: "etag-1",
    menu_version_id: "v1",
    store: {
      open_now: true,
      accepting_orders: true,
      hours: "18h às 23h",
      min_order_cents: 0,
      payment_methods: ["cash", "pix", "credit_card", "debit_card"],
      delivery_enabled: true,
      pickup_enabled: true,
      ...store,
    },
    zones: [{ id: ZONE, name: "Centro", fee_cents: 600, postal_code_prefixes: ["50"] }],
    items: [
      {
        id: PIZZA,
        name: "Pizza Calabresa",
        category: "Pizzas",
        price_cents: 4000,
        available: true,
        groups: [
          {
            id: "g1",
            name: "Borda",
            options: [{ id: BORDA, name: "Catupiry", price_cents: 500 }],
          },
        ],
      },
      { id: REFRI, name: "Refrigerante", category: "Bebidas", price_cents: 800, available: true },
    ],
    ...over,
  } as CompactMenu;
}

type Msg = Record<string, unknown>;
type Script = (body: { messages: Msg[] }) => Msg;
const call =
  (name: string, args: unknown = {}): Script =>
  () => ({
    content: null,
    tool_calls: [{ id: `c_${name}`, function: { name, arguments: JSON.stringify(args) } }],
  });
const say =
  (text: string): Script =>
  () => ({ content: text });
/** Repete o `resumo` devolvido pela ferramenta montar_carrinho. */
const sayResumo: Script = (body) => {
  const tool = [...body.messages].reverse().find((m) => m.role === "tool");
  const parsed = JSON.parse(String(tool?.content ?? "{}"));
  return { content: parsed.resumo ?? "ok" };
};
const sayNumero: Script = (body) => {
  const tool = [...body.messages].reverse().find((m) => m.role === "tool");
  const parsed = JSON.parse(String(tool?.content ?? "{}"));
  return { content: `Pedido #${parsed.numero} feito! Acompanhe: ${parsed.link_acompanhamento}` };
};

function world(
  opts: {
    menu?: CompactMenu;
    ctx?: Record<string, unknown> | null;
    audio?: boolean;
    quote?: (payload: Record<string, unknown>, n: number) => unknown;
    menuAfterRefresh?: CompactMenu;
    settings?: Record<string, unknown>;
    /** Emula o teto mensal de chamadas ao modelo do banco (ai_model_call_claim). */
    modelCallLimit?: number;
    /** Emula o limite por contato/hora do banco (ai_contact_rate_hit). */
    contactLimit?: number;
    rateError?: boolean;
    claimError?: boolean;
  } = {},
) {
  let modelCalls = 0;
  let contactHits = 0;
  let menu = opts.menu ?? makeMenu();
  const calls: Array<{ fn: string; args: Record<string, unknown> }> = [];
  const replies: string[] = [];
  const bodies: Array<Record<string, unknown>> = [];
  const usage: AiUsageEvent[] = [];
  let saved: Record<string, unknown> | null = null;
  let quoteN = 0;
  const scripts: Script[] = [];
  const transcribed: string[] = [];

  const ctxRow = () =>
    opts.ctx === null
      ? null
      : {
          restaurant_id: REST,
          empresa_id: "eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee",
          slug: "pizzaria",
          ai_enabled: true,
          audio_enabled: opts.audio === true,
          settings: { tone: "amigavel", upsell_enabled: true, ...(opts.settings ?? {}) },
          conversation: saved
            ? { mode: saved.p_mode, human_until: saved.p_human_until, cart: saved.p_cart }
            : null,
          usage: { ai_orders_month: 0 },
          ...(opts.ctx ?? {}),
        };

  const defaultQuote = (payload: Record<string, unknown>) => {
    const items = payload.items as Array<{
      product_id: string;
      quantity: number;
      modifiers?: Array<{ modifier_option_id: string }>;
    }>;
    let subtotal = 0;
    for (const it of items) {
      const p = menu.items.find((i) => i.id === it.product_id)!;
      let unit = p.price_cents;
      for (const m of it.modifiers ?? []) unit += 500;
      subtotal += unit * it.quantity;
    }
    const fee = payload.order_type === "delivery" ? 600 : 0;
    return {
      ok: true,
      amounts: { subtotal_cents: subtotal, delivery_fee_cents: fee, total_cents: subtotal + fee },
      errors: [],
    };
  };

  const service = {
    rpc: async (fn: string, args: Record<string, unknown>) => {
      calls.push({ fn, args });
      switch (fn) {
        case "ai_context_for_device":
          return { data: ctxRow(), error: null };
        case "ai_menu_compact": {
          const refreshed = calls.filter((c) => c.fn === "ai_menu_compact").length > 1;
          if (refreshed && opts.menuAfterRefresh) menu = opts.menuAfterRefresh;
          return { data: menu, error: null };
        }
        case "ai_quote": {
          quoteN += 1;
          const out = opts.quote
            ? opts.quote(args.p_payload as Record<string, unknown>, quoteN)
            : defaultQuote(args.p_payload as Record<string, unknown>);
          if (out && typeof out === "object" && "__error" in out)
            return { data: null, error: { message: String((out as { __error: string }).__error) } };
          return { data: out, error: null };
        }
        case "ai_create_order":
          return {
            data: {
              order_id: "o1",
              order_number: 42,
              tracking_url: "https://app.test/pedido/tok",
              amounts: {},
            },
            error: null,
          };
        case "ai_contact_rate_hit": {
          if (opts.rateError) return { data: null, error: { message: "boom" } };
          const limit = opts.contactLimit ?? 30;
          contactHits += 1;
          return {
            data: { allowed: contactHits <= limit, notify: contactHits === limit + 1 },
            error: null,
          };
        }
        case "ai_model_call_claim": {
          if (opts.claimError) return { data: null, error: { message: "boom" } };
          const limit = opts.modelCallLimit ?? 20000;
          if (modelCalls >= limit) return { data: { allowed: false }, error: null };
          modelCalls += 1;
          return { data: { allowed: true, used: modelCalls }, error: null };
        }
        case "ai_conversation_save":
          saved = args;
          return { data: null, error: null };
        default:
          return { data: null, error: null };
      }
    },
  };

  const deps: AiDeps = {
    service,
    reply: async (t) => {
      replies.push(t);
    },
    llm: async (body) => {
      bodies.push(body);
      const script = scripts.shift();
      if (!script) return { ok: false, status: 500 };
      const message = script(body as unknown as { messages: Msg[] });
      return {
        ok: true,
        model: "gpt-6-luna",
        latencyMs: 5,
        data: {
          choices: [{ message }],
          usage: {
            prompt_tokens: 1200,
            completion_tokens: 40,
            prompt_tokens_details: { cached_tokens: 1024 },
          },
        },
      };
    },
    recordUsage: async (u) => {
      usage.push(u);
    },
    transcribe: async (audio) => {
      transcribed.push(audio.messageId);
      return { text: "quero uma pizza calabresa para retirar", seconds: 7 };
    },
    now: () => Date.parse("2026-11-07T22:00:00Z"),
    menuCache: new Map(),
  };
  const hook = createAiHook(deps, true);
  const send = (text: string, extra: Record<string, unknown> = {}) =>
    hook.handle({
      deviceId: DEVICE,
      phone: "+5581999991234",
      text,
      contactName: "Maria Silva",
      messageId: extra.messageId ? String(extra.messageId) : `m${calls.length}`,
      ...extra,
    });
  const created = () => calls.filter((c) => c.fn === "ai_create_order");
  return {
    deps,
    hook,
    send,
    scripts,
    calls,
    replies,
    bodies,
    usage,
    transcribed,
    created,
    saved: () => saved,
  };
}

const DELIVERY_ARGS = {
  itens: [
    { product_id: PIZZA, quantity: 1, option_ids: [BORDA] },
    { product_id: REFRI, quantity: 1 },
  ],
  tipo: "delivery",
  endereco: {
    cep: "50010-000",
    rua: "Rua A",
    numero: "10",
    bairro: "Centro",
    cidade: "Recife",
    uf: "pe",
  },
  pagamento: "dinheiro",
  troco_para: 100,
};

describe("agente de IA do MobiPedidos", () => {
  it("fluxo completo de pedido delivery: total do servidor, 'sim' e criação", async () => {
    const w = world();
    w.scripts.push(call("montar_carrinho", DELIVERY_ARGS), sayResumo);
    expect(
      await w.send("quero uma pizza calabresa com catupiry e um refri", { messageId: "m1" }),
    ).toEqual({
      taken: true,
      action: "ai",
    });
    expect(w.replies[0]).toContain("*Total: R$ 59,00*");
    expect(w.replies[0]).toContain("Confirma o pedido?");
    expect(w.created()).toHaveLength(0);

    w.scripts.push(call("confirmar_pedido"), sayNumero);
    await w.send("sim", { messageId: "m2" });
    expect(w.created()).toHaveLength(1);
    const order = w.created()[0].args;
    expect(order.p_idempotency_key).toBe(`wa:${DEVICE}:m2`);
    expect(order.p_phone_e164).toBe("+5581999991234");
    const payload = order.p_payload as Record<string, any>;
    expect(payload.order_type).toBe("delivery");
    expect(payload.payment_method).toBe("cash");
    expect(payload.delivery.zone_id).toBe(ZONE);
    expect(payload.delivery.address).toMatchObject({ postal_code: "50010-000", state: "PE" });
    expect(payload.notes).toContain("Troco para R$ 100,00");
    expect(payload.items[0].modifiers).toEqual([{ modifier_option_id: BORDA }]);
    expect(w.replies[1]).toContain("#42");
    expect(w.replies[1]).toContain("https://app.test/pedido/tok");
    // carrinho zerado depois do pedido
    expect((w.saved()!.p_cart as any).draft).toBeNull();
  });

  it("não cria o pedido se montar e confirmar vierem na mesma mensagem (sem 'sim' do cliente)", async () => {
    const w = world();
    w.scripts.push(call("montar_carrinho", DELIVERY_ARGS), call("confirmar_pedido"), say("Pronto"));
    await w.send("quero tudo e já confirme");
    expect(w.created()).toHaveLength(0);
    const toolMsgs = w.bodies[2].messages as Msg[];
    expect(JSON.stringify(toolMsgs)).toContain("ainda não confirmou");
  });

  it("pickup: sem endereço e sem taxa", async () => {
    const w = world();
    w.scripts.push(
      call("montar_carrinho", {
        itens: [{ product_id: PIZZA, quantity: 2 }],
        tipo: "pickup",
        pagamento: "pix",
      }),
      sayResumo,
    );
    await w.send("2 pizzas para retirar, pago no pix");
    const quote = w.calls.find((c) => c.fn === "ai_quote")!;
    expect((quote.args.p_payload as any).order_type).toBe("pickup");
    expect((quote.args.p_payload as any).delivery).toBeUndefined();
    expect(w.replies[0]).toContain("*Total: R$ 80,00*");
    expect(w.replies[0]).toContain("Retirada na loja");
    w.scripts.push(call("confirmar_pedido"), sayNumero);
    await w.send("sim");
    expect(w.created()).toHaveLength(1);
  });

  it("loja fechada: não cota nem cria o pedido", async () => {
    const w = world({ menu: makeMenu({}, { open_now: false }) });
    w.scripts.push(
      call("montar_carrinho", {
        itens: [{ product_id: PIZZA, quantity: 1 }],
        tipo: "pickup",
        pagamento: "pix",
      }),
      say("Estamos fechados. Abrimos às 18h às 23h."),
    );
    await w.send("quero uma pizza");
    expect(w.calls.some((c) => c.fn === "ai_quote")).toBe(false);
    expect(w.created()).toHaveLength(0);
    expect(String(JSON.stringify(w.bodies[0].messages))).toContain("FECHADA");
    expect(w.replies[0]).toContain("fechados");
  });

  it("item indisponível: ID fora do cardápio nem chega ao ai_quote; erro do core volta ao modelo", async () => {
    const w = world();
    w.scripts.push(
      call("montar_carrinho", {
        itens: [{ product_id: "99999999-9999-4999-8999-999999999999", quantity: 1 }],
        tipo: "pickup",
        pagamento: "pix",
      }),
      say("Esse item não está disponível."),
    );
    await w.send("quero o item X");
    expect(w.calls.some((c) => c.fn === "ai_quote")).toBe(false);

    const w2 = world({
      quote: () => ({
        ok: false,
        errors: [{ code: "MP-ORDER-422-UNAVAILABLE", message_pt: "Pizza Calabresa acabou." }],
      }),
    });
    w2.scripts.push(
      call("montar_carrinho", {
        itens: [{ product_id: PIZZA, quantity: 1 }],
        tipo: "pickup",
        pagamento: "pix",
      }),
      say("Acabou, desculpe."),
    );
    await w2.send("uma pizza");
    expect(JSON.stringify(w2.bodies[1].messages)).toContain("Pizza Calabresa acabou.");
    expect(w2.created()).toHaveLength(0);
  });

  it("409-MENU_VERSION: busca o cardápio de novo e refaz a cotação", async () => {
    const v2 = makeMenu({ etag: "etag-2", menu_version_id: "v2" });
    const w = world({
      menuAfterRefresh: v2,
      quote: (payload, n) =>
        n === 1
          ? {
              ok: false,
              errors: [{ code: "MP-ORDER-409-MENU_VERSION", message_pt: "cardápio mudou" }],
            }
          : {
              ok: true,
              amounts: { subtotal_cents: 4000, delivery_fee_cents: 0, total_cents: 4000 },
              seen: payload.menu_version_id,
            },
    });
    w.scripts.push(
      call("montar_carrinho", {
        itens: [{ product_id: PIZZA, quantity: 1 }],
        tipo: "pickup",
        pagamento: "pix",
      }),
      sayResumo,
    );
    await w.send("uma pizza");
    const quotes = w.calls.filter((c) => c.fn === "ai_quote");
    expect(quotes).toHaveLength(2);
    expect((quotes[0].args.p_payload as any).menu_version_id).toBe("v1");
    expect((quotes[1].args.p_payload as any).menu_version_id).toBe("v2");
    expect(w.calls.filter((c) => c.fn === "ai_menu_compact")).toHaveLength(2);
    expect(w.replies[0]).toContain("R$ 40,00");
  });

  it("409 na criação com total igual: refaz com o cardápio novo e cria; total diferente: pede nova confirmação", async () => {
    const v2 = makeMenu({ etag: "etag-2", menu_version_id: "v2" });
    const w = world({ menuAfterRefresh: v2 });
    w.scripts.push(
      call("montar_carrinho", {
        itens: [{ product_id: PIZZA, quantity: 1 }],
        tipo: "pickup",
        pagamento: "pix",
      }),
      sayResumo,
    );
    await w.send("uma pizza", { messageId: "a1" });
    let first = true;
    const original = w.deps.service.rpc;
    w.deps.service.rpc = async (fn, args) => {
      if (fn === "ai_create_order" && first) {
        first = false;
        w.calls.push({ fn, args });
        return { data: null, error: { message: "MP-ORDER-409-MENU_VERSION" } };
      }
      return original(fn, args);
    };
    w.scripts.push(call("confirmar_pedido"), sayNumero);
    await w.send("sim", { messageId: "a2" });
    const creates = w.created();
    expect(creates).toHaveLength(2);
    expect((creates[1].args.p_payload as any).menu_version_id).toBe("v2");
    expect(w.replies[1]).toContain("#42");
  });

  it("áudio com módulo: transcreve, responde e soma audio_seconds", async () => {
    const w = world({ audio: true });
    w.scripts.push(say("Claro! Retirada ou entrega?"));
    await w.send("", {
      audio: { messageId: "aud1", mimeType: "audio/ogg", byteLength: 9000, seconds: 7 },
    });
    expect(w.transcribed).toEqual(["aud1"]);
    expect(JSON.stringify(w.bodies[0].messages)).toContain(
      "quero uma pizza calabresa para retirar",
    );
    const usage = w.calls.find((c) => c.fn === "ai_usage_add")!;
    expect(usage.args).toMatchObject({
      p_restaurant_id: REST,
      p_audio_seconds: 7,
      p_conversations: 1,
    });
    expect(w.replies[0]).toContain("Retirada");
  });

  it("áudio sem módulo: responde que só lê texto e não chama STT nem LLM", async () => {
    const w = world({ audio: false });
    await w.send("", { audio: { messageId: "aud2", mimeType: "audio/ogg", byteLength: 9000 } });
    expect(w.transcribed).toHaveLength(0);
    expect(w.bodies).toHaveLength(0);
    expect(w.replies).toEqual([AI_TEXT_ONLY_REPLY]);
  });

  it("modo humano silencia a IA; expirado volta a responder", async () => {
    const w = world({
      ctx: {
        conversation: { mode: "human", human_until: "2026-11-07T23:00:00Z", cart: null },
      },
    });
    expect(await w.send("oi")).toEqual({ taken: true, action: "ai_human" });
    expect(w.bodies).toHaveLength(0);
    expect(w.replies).toHaveLength(0);

    const w2 = world({
      ctx: { conversation: { mode: "human", human_until: "2026-11-07T21:00:00Z", cart: null } },
    });
    w2.scripts.push(say("Olá!"));
    expect(await w2.send("oi")).toEqual({ taken: true, action: "ai" });
    expect(w2.replies).toEqual(["Olá!"]);
  });

  it("chamar_humano grava modo humano por 60 min e manda a mensagem da loja", async () => {
    const w = world({ settings: { handoff_message: "Já chamo o Zé!" } });
    w.scripts.push(call("chamar_humano", { motivo: "cliente pediu" }));
    await w.send("quero falar com uma pessoa");
    expect(w.replies).toEqual(["Já chamo o Zé!"]);
    const save = w.saved()!;
    expect(save.p_mode).toBe("human");
    expect(Date.parse(String(save.p_human_until))).toBe(Date.parse("2026-11-07T23:00:00Z"));
  });

  it("2 falhas seguidas de entendimento chamam humano", async () => {
    const w = world();
    w.scripts.push(say("[[NAO_ENTENDI]] Pode explicar de outro jeito?"));
    await w.send("asdf");
    expect(w.replies[0]).toBe("Pode explicar de outro jeito?");
    expect(w.saved()!.p_mode).toBe("ai");
    w.scripts.push(say("[[NAO_ENTENDI]] Não entendi."));
    await w.send("qwer");
    expect(w.replies[1]).toBe(AI_DEFAULT_HANDOFF);
    expect(w.saved()!.p_mode).toBe("human");
  });

  it("guardrail de preço: valor inventado é barrado e vira resposta segura", async () => {
    const w = world();
    w.scripts.push(say("A pizza sai por R$ 12,34!"), say("Sai por R$ 12,34, garanto."));
    await w.send("quanto é a pizza?");
    expect(w.replies[0]).not.toContain("12,34");
    expect(w.bodies).toHaveLength(2);
    // preço do cardápio passa
    const w2 = world();
    w2.scripts.push(say("A Pizza Calabresa custa R$ 40,00."));
    await w2.send("quanto é a pizza?");
    expect(w2.replies[0]).toContain("R$ 40,00");
  });

  it("LLM: teto de saída, 5 ferramentas, cache por etag, histórico de 12 e medição", async () => {
    const w = world();
    for (let i = 0; i < 8; i++) {
      w.scripts.push(say(`resposta ${i}`));
      await w.send(`mensagem ${i}`);
    }
    const body = w.bodies[0] as Record<string, any>;
    expect(body.tools.map((t: any) => t.function.name)).toEqual([
      "ver_cardapio",
      "montar_carrinho",
      "confirmar_pedido",
      "status_pedido",
      "chamar_humano",
    ]);
    expect(body.max_tokens).toBeLessThanOrEqual(600 + 1024);
    expect(typeof body.prompt_cache_key).toBe("string");
    // prefixo estável idêntico entre turnos (cache) e etag diferente muda a chave
    expect(w.bodies[0].messages[0]).toEqual(w.bodies[5].messages[0]);
    expect(w.bodies[0].prompt_cache_key).toBe(w.bodies[5].prompt_cache_key);
    const last = w.bodies[7].messages as Msg[];
    const history = last.filter((m) => m.role === "user" || m.role === "assistant");
    expect(history.length).toBeLessThanOrEqual(13);
    expect(w.usage[0]).toMatchObject({
      model: "gpt-6-luna",
      inputTokens: 1200,
      cachedInputTokens: 1024,
      outputTokens: 40,
      outcome: "ok",
    });
    expect(w.usage).toHaveLength(8);
    // conversa nova conta uma vez
    expect(w.calls.filter((c) => c.fn === "ai_usage_add")).toHaveLength(1);
  });

  it("ver_cardapio lista categorias e detalha itens com opções", async () => {
    const w = world();
    w.scripts.push(
      call("ver_cardapio", {}),
      call("ver_cardapio", { categoria: "pizza" }),
      say("ok"),
    );
    await w.send("o que tem?");
    const m1 = JSON.stringify(w.bodies[1].messages);
    expect(m1).toContain("Pizzas");
    const m2 = JSON.stringify(w.bodies[2].messages);
    expect(m2).toContain(BORDA);
    expect(m2).toContain("R$ 40,00");
  });

  it("status_pedido devolve o último pedido do contato", async () => {
    const w = world();
    w.scripts.push(call("status_pedido"), say("Veja o pedido no link."));
    await w.send("cadê meu pedido?");
    expect(JSON.stringify(w.bodies[1].messages)).toContain("ainda não fez pedido");
  });

  it("erro do LLM: resposta segura sem quebrar", async () => {
    const w = world();
    await w.send("oi");
    expect(w.replies).toHaveLength(1);
  });

  it("prompt estável cita só dados do cardápio e é idêntico para o mesmo etag", () => {
    const a = buildStablePrompt({ tone: "formal", greeting: "Olá!" }, makeMenu());
    const b = buildStablePrompt({ tone: "formal", greeting: "Olá!" }, makeMenu());
    expect(a).toBe(b);
    expect(a).not.toContain("open_now");
    expect(a).toContain("Olá!");
  });

  it("utilitários de preço", () => {
    expect(formatBRL(123456)).toBe("R$ 1.234,56");
    expect(extractPricesCents("de R$ 1.234,56 por R$ 9,5 ou R$ 10")).toEqual([123456, 950, 1000]);
  });
});

describe("gancho no inbound (Trem 1 preservado)", () => {
  const CONN = {
    restaurant_id: REST,
    status: "connected",
    bot_enabled: true,
    menu_reply_enabled: true,
    store_menu_url: "https://app.test/store/pizzaria",
  };
  function run(aiCtx: unknown, aiEnabled: boolean) {
    const replies: string[] = [];
    const llmCalls: number[] = [];
    const service = {
      rpc: async (fn: string) => {
        if (fn === "whatsapp_connection_for_device") return { data: CONN, error: null };
        if (fn === "ai_context_for_device") return { data: aiCtx, error: null };
        if (fn === "ai_menu_compact") return { data: makeMenu(), error: null };
        if (fn === "ai_contact_rate_hit")
          return { data: { allowed: true, notify: false }, error: null };
        if (fn === "ai_model_call_claim") return { data: { allowed: true }, error: null };
        return { data: null, error: null };
      },
    };
    const aiDeps: AiDeps = {
      service,
      reply: async (t) => {
        replies.push(t);
      },
      llm: async () => {
        llmCalls.push(1);
        return {
          ok: true,
          model: "m",
          latencyMs: 1,
          data: { choices: [{ message: { content: "Oi! Sou a IA." } }] },
        };
      },
      menuCache: new Map(),
    };
    return {
      replies,
      llmCalls,
      exec: () =>
        handlePedidosInbound(
          {
            enabled: true,
            service,
            reply: async (t) => {
              replies.push(t);
            },
            memory: new Map(),
            ai: createAiHook(aiDeps, aiEnabled),
          },
          { deviceId: DEVICE, contactNumber: PHONE_RAW, text: "oi" },
        ),
    };
  }

  it("device sem IA (linha vazia, ai_enabled=false ou flag off) continua no Trem 1", async () => {
    for (const [ctx, flag] of [
      [null, true],
      [{ restaurant_id: REST, ai_enabled: false }, true],
      [
        {
          restaurant_id: REST,
          ai_enabled: true,
          audio_enabled: false,
          settings: {},
          conversation: null,
        },
        false,
      ],
    ] as const) {
      const t = run(ctx, flag);
      expect(await t.exec()).toEqual({ handled: true, action: "menu_reply" });
      expect(t.replies).toEqual([
        "Olá! Faça seu pedido pelo nosso cardápio: https://app.test/store/pizzaria",
      ]);
      expect(t.llmCalls).toHaveLength(0);
    }
  });

  it("device com IA ativa: a mensagem vai para o agente, não para o link do cardápio", async () => {
    const t = run(
      {
        restaurant_id: REST,
        empresa_id: null,
        ai_enabled: true,
        audio_enabled: false,
        settings: {},
        conversation: null,
      },
      true,
    );
    expect(await t.exec()).toEqual({ handled: true, action: "ai" });
    expect(t.replies).toEqual(["Oi! Sou a IA."]);
  });

  it("opt-out SAIR segue valendo antes da IA", async () => {
    const t = run(
      { restaurant_id: REST, ai_enabled: true, settings: {}, conversation: null },
      true,
    );
    const r = await handlePedidosInbound(
      {
        enabled: true,
        service: {
          rpc: async (fn: string) => ({
            data: fn === "whatsapp_connection_for_device" ? CONN : null,
            error: null,
          }),
        },
        reply: async () => {},
        ai: {
          enabled: true,
          handle: async () => {
            throw new Error("não deveria chamar");
          },
        },
      },
      { deviceId: DEVICE, contactNumber: PHONE_RAW, text: "SAIR" },
    );
    expect(r).toEqual({ handled: true, action: "opt_out" });
    void t;
  });
});

describe("limites da IA antes do modelo (revisão de segurança)", () => {
  it("teto mensal: passa ao humano com mensagem educada, registra e não chama o modelo", async () => {
    const w = world({ ctx: { usage: { ai_orders_month: 1000, fair_use_limit: 1000 } } });
    w.scripts.push(say("não deve ser usada"));
    expect(await w.send("quero uma pizza")).toEqual({ taken: true, action: "ai" });
    expect(w.bodies).toHaveLength(0);
    expect(w.replies).toHaveLength(1);
    expect(w.replies[0]).toContain("limite deste mês");
    expect(w.saved()).toMatchObject({ p_mode: "human" });
  });

  it("abaixo do teto mensal a IA responde normalmente", async () => {
    const w = world({ ctx: { usage: { ai_orders_month: 999, fair_use_limit: 1000 } } });
    w.scripts.push(say("Olá!"));
    await w.send("oi");
    expect(w.bodies).toHaveLength(1);
    expect(w.replies).toEqual(["Olá!"]);
  });

  it("o teto vem do banco: com fair_use_limit menor, a IA para antes", async () => {
    const w = world({ ctx: { usage: { ai_orders_month: 50, fair_use_limit: 50 } } });
    w.scripts.push(say("não"));
    await w.send("oi");
    expect(w.bodies).toHaveLength(0);
  });

  it("limite por contato/hora vem do banco: passam até o teto, a 1ª bloqueada avisa, as outras ficam mudas", async () => {
    const w = world({ contactLimit: 3 });
    for (let i = 0; i < 8; i++) w.scripts.push(say(`r${i}`));
    for (let i = 0; i < 3; i++) await w.send(`msg ${i}`);
    expect(w.bodies).toHaveLength(3);
    await w.send("msg 3");
    await w.send("msg 4");
    await w.send("msg 5");
    expect(w.bodies).toHaveLength(3);
    expect(w.replies).toHaveLength(4);
    expect(w.replies[3]).toContain("muitas mensagens");
    const hit = w.calls.find((c) => c.fn === "ai_contact_rate_hit")!;
    expect(hit.args).toEqual({ p_device_id: DEVICE, p_phone_e164: "+5581999991234" });
  });

  it("mensagens simultâneas: a contagem é do banco, não do estado da conversa", async () => {
    const w = world({ contactLimit: 2 });
    for (let i = 0; i < 6; i++) w.scripts.push(say(`r${i}`));
    // Contatos diferentes no mesmo isolate não serializam; aqui o teto do banco é que segura.
    await Promise.all([w.send("a"), w.send("b"), w.send("c"), w.send("d")]);
    expect(w.bodies).toHaveLength(2);
    expect(w.saved()?.p_cart).not.toHaveProperty("rl");
  });

  it("erro na RPC do limite por contato: não chama o modelo nem responde (falha fechada)", async () => {
    const w = world({ rateError: true });
    w.scripts.push(say("não"));
    await w.send("oi");
    expect(w.bodies).toHaveLength(0);
    expect(w.replies).toHaveLength(0);
  });

  it("teto mensal de chamadas ao modelo: cada chamada passa pelo banco antes do LLM", async () => {
    const w = world({ modelCallLimit: 1 });
    w.scripts.push(call("ver_cardapio"), say("não deve chegar"));
    expect(await w.send("tem pizza?")).toEqual({ taken: true, action: "ai" });
    // 1ª chamada liberada; a 2ª (depois da ferramenta) é recusada pelo banco.
    expect(w.bodies).toHaveLength(1);
    expect(w.calls.filter((c) => c.fn === "ai_model_call_claim")).toHaveLength(2);
    expect(w.replies.at(-1)).toContain("limite deste mês");
    expect(w.saved()).toMatchObject({ p_mode: "human" });
  });

  it("teto de chamadas atingido antes do turno: nem o modelo nem o STT são chamados", async () => {
    const w = world({ modelCallLimit: 0, audio: true });
    w.scripts.push(say("não"));
    await w.send("", {
      audio: { messageId: "aud1", mimeType: "audio/ogg", byteLength: 1000, seconds: 3 },
    });
    expect(w.transcribed).toHaveLength(0);
    expect(w.bodies).toHaveLength(0);
    expect(w.replies[0]).toContain("limite deste mês");
  });

  it("erro na RPC do teto de chamadas: não chama o modelo (falha fechada)", async () => {
    const w = world({ claimError: true });
    w.scripts.push(say("não"));
    await w.send("oi");
    expect(w.bodies).toHaveLength(0);
  });

  it("o agente não tem número fixo de teto (vem do banco)", async () => {
    const { readFileSync } = await import("node:fs");
    const src = readFileSync("supabase/functions/_shared/pedidos-ai-agent.ts", "utf8");
    expect(src).not.toMatch(/AI_CONTACT_HOURLY_LIMIT|AI_CONTACT_WINDOW_MS/);
    expect(src).toContain("ai_model_call_claim");
    expect(src).toContain("ai_contact_rate_hit");
  });
});
