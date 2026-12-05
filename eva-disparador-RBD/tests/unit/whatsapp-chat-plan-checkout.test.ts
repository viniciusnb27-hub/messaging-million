// Trem Vendas MVP (F1): OPEN_PLAN_CHECKOUT:plan=<código> (flag eva.venda_pix_chat) abre ou
// continua o cadastro guiado do chat com o plano já escolhido. O PIX só sai pelo checkout() de
// sempre, com o valor da tabela; retry nunca cria sessão nem cobrança nova.
import { describe, expect, it } from "vitest";
import {
  loadVendaPixChat,
  parsePlanCheckoutMarker,
  startWhatsAppChatPlanCheckout,
  stripPlanCheckoutMarker,
} from "../../supabase/functions/_shared/whatsapp-chat-registration";
import { BIRTH, CONVERSATION, PIN, chatTexts, fakeWorld } from "./helpers/whatsapp-chat-fake-world";

const CREATED = {
  status: 200,
  body: {
    status: "CREATED",
    paymentUrl: "https://www.asaas.com/i/abc",
    pix: { copyPaste: "00020126PIXCOPIAECOLA" },
  },
};

const checkoutCalls = (world: ReturnType<typeof fakeWorld>) =>
  world.portal.filter((call) => call.fn === "eva-patient-plan-checkout");

describe("marcador OPEN_PLAN_CHECKOUT", () => {
  it("lê só planos de tabela e sempre tira o marcador do texto", () => {
    expect(parsePlanCheckoutMarker("Ótimo!\nOPEN_PLAN_CHECKOUT:plan=FAMILY")).toEqual({
      requested: true,
      planCode: "FAMILY",
      responseWithoutMarker: "Ótimo!",
    });
    expect(parsePlanCheckoutMarker("OPEN_PLAN_CHECKOUT:plan=dual").planCode).toBe("DUAL");
    // Fora do enum, sem plano ou dois planos diferentes: recusado, e o marcador sai do texto.
    for (const text of [
      "OPEN_PLAN_CHECKOUT:plan=GOLD",
      "OPEN_PLAN_CHECKOUT:plan=COMPANY_1",
      "OPEN_PLAN_CHECKOUT",
      "OPEN_PLAN_CHECKOUT:plan=INDIVIDUAL\nOPEN_PLAN_CHECKOUT:plan=FAMILY",
    ]) {
      const parsed = parsePlanCheckoutMarker(text);
      expect(parsed.requested).toBe(true);
      expect(parsed.planCode).toBeNull();
      expect(parsed.responseWithoutMarker).not.toContain("OPEN_PLAN_CHECKOUT");
    }
    expect(stripPlanCheckoutMarker("Vou gerar OPEN_PLAN_CHECKOUT:plan=DUAL agora")).toBe(
      "Vou gerar  agora",
    );
    expect(parsePlanCheckoutMarker("Oi, tudo bem?")).toEqual({
      requested: false,
      planCode: null,
      responseWithoutMarker: "Oi, tudo bem?",
    });
  });

  it("flag eva.venda_pix_chat: erro ou ausência da RPC = desligada (fail-closed)", async () => {
    const world = fakeWorld();
    // O banco falso não conhece a RPC (lança): desligada.
    expect(await loadVendaPixChat(world.deps, CONVERSATION)).toBe(false);
    const on = { ...world.deps, rpc: async () => ({ data: true, error: null }) };
    expect(await loadVendaPixChat(on, CONVERSATION)).toBe(true);
    const failed = { ...world.deps, rpc: async () => ({ data: true, error: { code: "42501" } }) };
    expect(await loadVendaPixChat(failed, CONVERSATION)).toBe(false);
  });

  it("plano fora da tabela é recusado sem abrir sessão nem cobrança", async () => {
    const world = fakeWorld();
    expect(await startWhatsAppChatPlanCheckout(world.deps, CONVERSATION, "GOLD")).toBeNull();
    expect(world.calls).toHaveLength(0);
    expect(world.session).toBeNull();
    expect(world.logs.map((log) => log.event)).toContain("whatsapp_chat_plan_checkout_refused");
  });

  it("cadastro pelo chat desligado: nada acontece", async () => {
    const world = fakeWorld();
    const off = {
      ...world.deps,
      rpc: async () => ({ data: { enabled: false }, error: null }),
    };
    expect(await startWhatsAppChatPlanCheckout(off, CONVERSATION, "INDIVIDUAL")).toBeNull();
    expect(world.session).toBeNull();
  });

  it("quem já tem conta vai direto à confirmação do plano, com o valor da tabela", async () => {
    const world = fakeWorld();
    world.phoneHasAccount = true;
    const start = await startWhatsAppChatPlanCheckout(world.deps, CONVERSATION, "FAMILY");
    expect(start).toContain("Você já tem cadastro na MobiMedical com este celular.");
    expect(start).toContain("Plano Familiar: R$ 99,90 por mês.");
    expect(world.session).toMatchObject({ step: "PLAN_CONFIRM", planCode: "FAMILY" });
    // Nada é cobrado antes do SIM.
    expect(checkoutCalls(world)).toHaveLength(0);

    world.checkout = CREATED;
    const pix = chatTexts(await world.say("sim"));
    expect(pix).toContain("00020126PIXCOPIAECOLA");
    expect(checkoutCalls(world)).toHaveLength(1);
    expect(checkoutCalls(world)[0].body).toMatchObject({ plan_code: "FAMILY" });
    expect(checkoutCalls(world)[0].body).not.toHaveProperty("amount");
    expect(checkoutCalls(world)[0].body).not.toHaveProperty("value");
  });

  it("retry com pagamento aberto reenvia o mesmo PIX (mesma chave, mesmo plano), sem sessão nova", async () => {
    const world = fakeWorld();
    world.phoneHasAccount = true;
    world.checkout = CREATED;
    await startWhatsAppChatPlanCheckout(world.deps, CONVERSATION, "FAMILY");
    await world.say("sim");
    const sessionId = world.session!.id;
    expect(world.session!.step).toBe("AWAITING_PAYMENT");

    // Novo job (retry) e até um plano diferente: o pagamento aberto é o mesmo.
    const again = await startWhatsAppChatPlanCheckout(world.deps, CONVERSATION, "FAMILY");
    const other = await startWhatsAppChatPlanCheckout(world.deps, CONVERSATION, "INDIVIDUAL");
    expect(again).toContain("00020126PIXCOPIAECOLA");
    expect(other).toContain("00020126PIXCOPIAECOLA");
    const calls = checkoutCalls(world);
    expect(calls).toHaveLength(3);
    const keys = new Set(calls.map((call) => call.body.idempotency_key));
    expect(keys.size).toBe(1);
    expect(calls.every((call) => call.body.plan_code === "FAMILY")).toBe(true);
    expect(world.session!.id).toBe(sessionId);
    expect(world.logs.map((log) => log.event)).toContain("whatsapp_chat_plan_checkout_replay");
  });

  it("plano já pago: avisa que está ativo e não cobra de novo", async () => {
    const world = fakeWorld();
    world.phoneHasAccount = true;
    await startWhatsAppChatPlanCheckout(world.deps, CONVERSATION, "INDIVIDUAL");
    world.session!.paid = true;
    world.session!.step = "PAID";
    const text = await startWhatsAppChatPlanCheckout(world.deps, CONVERSATION, "INDIVIDUAL");
    expect(text).toContain("já está ativo");
    expect(checkoutCalls(world)).toHaveLength(0);
  });

  it("plano que não cabe (dependentes) ou indisponível: mostra o menu da tabela", async () => {
    const world = fakeWorld();
    world.phoneHasAccount = true;
    const text = await startWhatsAppChatPlanCheckout(world.deps, CONVERSATION, "FAMILY_PLUS_2");
    expect(text).toContain("Agora escolha o seu plano");
    expect(world.session).toMatchObject({ step: "PLAN_CHOOSE" });
  });

  it("sem conta: abre o cadastro guiado, continua o fluxo aberto e confirma o plano no fim", async () => {
    const world = fakeWorld();
    const start = await startWhatsAppChatPlanCheckout(world.deps, CONVERSATION, "DUAL");
    expect(start).toContain("Qual é o seu nome completo?");
    expect(start).toContain("confirmo o plano Duplo");
    expect(world.session).toMatchObject({
      flow: "REGISTRATION",
      step: "ASK_NAME",
      planCode: "DUAL",
    });
    const sessionId = world.session!.id;

    expect(chatTexts(await world.say("Maria Souza"))).toContain("data de nascimento");
    // Retry do mesmo marcador no meio do cadastro: continua de onde parou, sem sessão nova.
    const savesBefore = world.calls.filter((c) => c.fn === "eva_whatsapp_chat_session_save").length;
    const resumed = await startWhatsAppChatPlanCheckout(world.deps, CONVERSATION, "DUAL");
    expect(resumed).toContain("Vamos continuar o seu cadastro de onde parou.");
    expect(resumed).toContain("data de nascimento");
    const newSaves = world.calls
      .filter((c) => c.fn === "eva_whatsapp_chat_session_save")
      .slice(savesBefore)
      .map((c) => c.args.p_patch);
    expect(newSaves).toEqual([{ touch: true, planCode: "DUAL" }]);
    expect(world.session!.id).toBe(sessionId);
    expect(world.session!.step).toBe("ASK_BIRTH_DATE");

    expect(chatTexts(await world.say(BIRTH))).toContain("CPF");
    expect(chatTexts(await world.say("529.982.247-25"))).toContain("dependentes");
    // O cadastro segue igual: o aceite (e a fidelidade, quando ligada) continua obrigatório.
    expect(chatTexts(await world.say("não"))).toContain("AUTORIZO");
    expect(chatTexts(await world.say("Autorizo"))).toContain("crie um PIN de 4 números");
    expect(chatTexts(await world.say(PIN))).toContain("Digite o PIN de novo");
    const done = chatTexts(await world.say(PIN));
    expect(done).toContain("Sua conta MobiMedical foi criada");
    // Plano pré-escolhido: confirmação direta, sem o menu.
    expect(done).toContain("Plano Duplo: R$ 59,90 por mês.");
    expect(done).not.toContain("Agora escolha o seu plano");
    expect(world.session).toMatchObject({ step: "PLAN_CONFIRM", planCode: "DUAL" });
    expect(checkoutCalls(world)).toHaveLength(0);

    world.checkout = CREATED;
    expect(chatTexts(await world.say("sim"))).toContain("00020126PIXCOPIAECOLA");
    expect(checkoutCalls(world)).toHaveLength(1);
    expect(world.history.join("\n")).not.toContain("52998224725");
    expect(world.history.join("\n")).not.toContain(PIN);
  });
});
