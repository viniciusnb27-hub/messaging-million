// Alinhamento 27/10: a venda autônoma 100% pelo WhatsApp (flag eva.whatsapp_cadastro_chat).
// O roteiro do #938 (planVendaAutonomaTurn com chat=true) emite OPEN_EVA_PATIENT_REGISTRATION e
// o process-message entrega esse marcador aos passos da C1/C2 (#955/#960): aqui o roteiro roda
// de verdade e seguido da máquina de estados real da C1, com o banco falso dela. Dependência:
// os arquivos da C1 precisam estar na base (estão, empilhados neste branch até o trem 31).
import { describe, expect, it } from "vitest";
import { planAdLeadTurn } from "../../supabase/functions/_shared/ad-lead-script.ts";
import {
  parseOfficialPlans,
  type OfficialPlan,
} from "../../supabase/functions/_shared/sales-n2.ts";
import { startWhatsAppChatRegistration } from "../../supabase/functions/_shared/whatsapp-chat-registration";
import {
  planVendaAutonomaTurn,
  VENDA_AUTONOMA_CHAT_RULES,
  type VendaAutonomaContext,
} from "../../supabase/functions/_shared/venda-autonoma.ts";
import { BIRTH, chatTexts, CONVERSATION, fakeWorld, PIN } from "./helpers/whatsapp-chat-fake-world";

const OFFICIAL = parseOfficialPlans([
  { id: "1", name: "Empresa 1 vida", amountCents: 3990, billingInterval: "monthly" },
  { id: "2", name: "Empresa 2 vidas", amountCents: 7980, billingInterval: "monthly" },
  { id: "3", name: "Empresa 3 vidas", amountCents: 11970, billingInterval: "monthly" },
  { id: "4", name: "Empresa 4 vidas", amountCents: 15960, billingInterval: "monthly" },
  { id: "5", name: "P.A. Individual", amountCents: 3990, billingInterval: "monthly" },
  { id: "6", name: "P.A. Duplo", amountCents: 5990, billingInterval: "monthly" },
]) as OfficialPlan[];

const ctxOf = (over: Partial<VendaAutonomaContext> = {}): VendaAutonomaContext => ({
  enabled: true,
  client_status: null,
  trial_used: false,
  portal_link_sent: false,
  pending_payment: false,
  hours_since_previous_user: null,
  consultation_prices: [],
  ...over,
});

const DISPARO =
  "Oi! Aqui é a Eva, da MobiMedical. Para MEI: médico por vídeo 24 horas pelo celular, e a primeira consulta é grátis. Posso te contar como funciona?";

/** Uma resposta do roteiro com o chat ligado: texto pronto (ou null, a IA escreve) e marcador. */
function sale(
  message: string,
  history: { role: "user" | "assistant"; content: string }[],
  over: {
    ctx?: Partial<VendaAutonomaContext>;
    chat?: boolean;
    lead?: Record<string, unknown>;
  } = {},
) {
  const previousAssistant = [...history].reverse().find((m) => m.role === "assistant")!.content;
  const earlierUserMessages = history.filter((m) => m.role === "user").map((m) => m.content);
  const base = planAdLeadTurn(
    { message, previousAssistant, earlierUserMessages, messageHasCpf: false },
    { clinicEnabled: true, prontoEnabled: true, magicLinkEnabled: true },
    null,
  );
  const plan = planVendaAutonomaTurn(
    base,
    {
      message,
      previousAssistant,
      earlierUserMessages,
      leadData: { ...(over.lead ?? {}), ...base.leadFields },
      plans: OFFICIAL,
      contactFirstName: "Maria",
      chat: over.chat ?? true,
    },
    ctxOf(over.ctx),
  );
  return plan;
}

describe("venda 100% pelo WhatsApp: textos do roteiro com o chat ligado", () => {
  it("nenhum texto pronto manda para o portal; o convite é o cadastro por aqui", () => {
    const history = [{ role: "assistant" as const, content: DISPARO }];
    const price = sale("Quanto custa?", history);
    expect(price.templateReply).toContain("R$ 39,90");
    const family = sale("só pra mim", [
      { role: "assistant", content: DISPARO },
      { role: "user", content: "oi" },
      {
        role: "assistant",
        content: "A primeira consulta é grátis. É só para você ou também para sua família?",
      },
    ]);
    expect(family.templateReply).toContain("Quer fazer o cadastro agora, por aqui mesmo?");
    for (const r of [price, family]) expect(r.templateReply).not.toMatch(/portal|link/i);

    expect(sale("sim", history).templateReply).toContain("OPEN_EVA_PATIENT_REGISTRATION");
    expect(sale("oi", history, { ctx: { trial_used: true } }).templateReply).toContain(
      "Eu cuido do cadastro e do PIX",
    );
    expect(sale("oi", history, { ctx: { pending_payment: true } }).templateReply).toContain(
      "gere o PIX aqui no chat",
    );
  });

  it("a IA recebe regras de chat: sem portal, sem pedir CPF, marcador no aceite", () => {
    const history = [{ role: "assistant" as const, content: DISPARO }];
    const objection = sale("achei caro", history);
    expect(objection.turn.promptBlock).toContain(VENDA_AUTONOMA_CHAT_RULES);
    expect(VENDA_AUTONOMA_CHAT_RULES).toContain("OPEN_EVA_PATIENT_REGISTRATION");
    expect(VENDA_AUTONOMA_CHAT_RULES).toMatch(/nunca pede nem repete CPF, PIN/);
    expect(VENDA_AUTONOMA_CHAT_RULES).not.toContain("no portal");
  });

  it("chat desligado: o roteiro continua mandando para o portal", () => {
    const history = [{ role: "assistant" as const, content: DISPARO }];
    const r = sale("sim", history, { chat: false });
    expect(r.templateReply).toContain("link seguro do portal");
    const asked = [
      { role: "assistant" as const, content: DISPARO },
      { role: "user" as const, content: "oi" },
      { role: "assistant" as const, content: "É só para você ou também para sua família?" },
    ];
    expect(sale("só pra mim", asked, { chat: false }).templateReply).toContain("link do portal");
  });

  it("B2B de 3 vidas: você e seus colaboradores, sem plano família, convite pelo chat", () => {
    const first = sale("tenho uma empresa", [{ role: "assistant", content: DISPARO }]);
    expect(first.templateReply).toContain("seus colaboradores");
    expect(first.templateReply).not.toMatch(/famíli/i);
    const price = sale(
      "3",
      [
        { role: "assistant", content: DISPARO },
        { role: "user", content: "tenho uma empresa" },
        { role: "assistant", content: first.templateReply! },
      ],
      { lead: { tipo_cliente: "empresa" } },
    );
    expect(price.templateReply).toContain("Empresa 3 vidas");
    expect(price.templateReply).toContain("R$ 119,70");
    expect(price.templateReply).toContain("por aqui mesmo");
    expect(price.templateReply).not.toMatch(/portal|famíli/i);
  });
});

describe("venda 100% pelo WhatsApp: compra completa até o PIX (roteiro + passos da C1)", () => {
  it("MEI aceita no chat, cadastra com CPF, cria o PIN, escolhe o plano e recebe o PIX", async () => {
    const world = fakeWorld();
    const history: { role: "user" | "assistant"; content: string }[] = [
      { role: "assistant", content: DISPARO },
    ];
    // 1. Venda (roteiro do #938): pergunta, preço e aceite.
    const a = sale("Quanto custa?", history);
    history.push(
      { role: "user", content: "Quanto custa?" },
      { role: "assistant", content: a.templateReply! },
    );
    const b = sale("só pra mim", history);
    expect(b.templateReply).toContain("Individual");
    history.push(
      { role: "user", content: "só pra mim" },
      { role: "assistant", content: b.templateReply! },
    );
    const accept = sale("pode ser", history);
    expect(accept.turn.forcedMarker).toBe("OPEN_EVA_PATIENT_REGISTRATION");
    expect(accept.templateReply).toContain("OPEN_EVA_PATIENT_REGISTRATION");

    // 2. O marcador vira o primeiro passo do cadastro no chat (C1), não o link do portal.
    const start = await startWhatsAppChatRegistration(world.deps, CONVERSATION);
    expect(start).toContain("Qual é o seu nome completo?");
    expect(start).not.toMatch(/entrada-clinica|challenge/);

    // 3. Cadastro com CPF, sem dependentes, consentimento e PIN criado pelo próprio paciente.
    expect(chatTexts(await world.say("Maria Souza"))).toContain("data de nascimento");
    expect(chatTexts(await world.say(BIRTH))).toContain("CPF");
    expect(chatTexts(await world.say("529.982.247-25"))).toContain("dependentes");
    expect(chatTexts(await world.say("não"))).toContain("AUTORIZO");
    expect(chatTexts(await world.say("Autorizo"))).toContain("crie um PIN de 4 números");
    expect(chatTexts(await world.say(PIN))).toContain("Digite o PIN de novo");
    const done = chatTexts(await world.say(PIN));
    expect(done).toContain("Sua conta MobiMedical foi criada");
    expect(done).toContain("1. Individual: R$ 39,90 por mês");

    // 4. Plano e PIX no chat.
    expect(chatTexts(await world.say("1"))).toContain("Plano Individual: R$ 39,90 por mês");
    world.checkout = {
      status: 200,
      body: {
        status: "CREATED",
        paymentUrl: "https://www.asaas.com/i/abc",
        pix: { copyPaste: "00020126PIXCOPIAECOLA" },
      },
    };
    const pix = chatTexts(await world.say("sim"));
    expect(pix).toContain("00020126PIXCOPIAECOLA");

    // O número cadastrado é confiável: nenhum código (OTP) foi pedido em todo o fluxo, e o
    // CPF nunca ficou no histórico nem numa resposta.
    expect(world.calls.some((c) => c.fn === "eva_whatsapp_chat_otp_issue")).toBe(false);
    expect(world.history.join("\n")).not.toContain("52998224725");
    expect(world.history.join("\n")).not.toContain(PIN);
  });

  it("quem já tem cadastro e cobrança aberta vai direto ao plano e ao PIX", async () => {
    const world = fakeWorld();
    world.phoneHasAccount = true;
    const history = [{ role: "assistant" as const, content: DISPARO }];
    const offer = sale("oi", history, { ctx: { pending_payment: true } });
    expect(offer.templateReply).toContain("PIX aqui no chat");
    history.push(
      { role: "user", content: "oi" },
      { role: "assistant", content: offer.templateReply! },
    );
    const accept = sale("sim", history, { ctx: { pending_payment: true } });
    expect(accept.turn.forcedMarker).toBe("OPEN_EVA_PATIENT_REGISTRATION");
    const start = await startWhatsAppChatRegistration(world.deps, CONVERSATION);
    expect(start).toContain("Você já tem cadastro na MobiMedical com este celular");
    expect(start).toContain("Agora escolha o seu plano");
  });
});
