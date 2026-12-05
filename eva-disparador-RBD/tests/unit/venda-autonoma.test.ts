import { describe, expect, it } from "vitest";
import { planAdLeadTurn } from "../../supabase/functions/_shared/ad-lead-script.ts";
import { decideSalesRoute } from "../../supabase/functions/_shared/eden-v2.ts";
import { isInboundOptoutRequest } from "../../supabase/functions/_shared/optout.ts";
import { applyForcedMarker } from "../../supabase/functions/_shared/receptive-sales-turn.ts";
import {
  type OfficialPlan,
  parseOfficialPlans,
  TEMPLATE_LINK,
} from "../../supabase/functions/_shared/sales-n2.ts";
import {
  COMEBACK_HOURS,
  planVendaAutonomaTurn,
  portalLinkLead,
  TEMPLATE_ASK_FAMILY_SIZE,
  TEMPLATE_COMEBACK,
  TEMPLATE_COMEBACK_LINK,
  TEMPLATE_PENDING_PAYMENT,
  type VendaAutonomaContext,
  VENDA_AUTONOMA_RULES,
} from "../../supabase/functions/_shared/venda-autonoma.ts";

const plan = (id: string, name: string, amountCents: number, billingInterval = "monthly") => ({
  id,
  name,
  amountCents,
  billingInterval,
});

// Mesma tabela oficial usada no teste da N2 (lida da produção em 26/10/2026).
const OFFICIAL = parseOfficialPlans([
  plan("1", "Empresa 1 vida", 3990),
  plan("2", "Empresa 2 vidas", 7980),
  plan("3", "Empresa 3 vidas", 11970),
  plan("4", "Empresa 4 vidas", 15960),
  plan("5", "P.A. Individual", 3990),
  plan("6", "P.A. Duplo", 5990),
  plan("7", "P.A. Familiar 89,90 - titular + 2 dependentes", 8990),
  plan("8", "P.A. Familiar + 1 pessoa (4 vidas)", 10890),
  plan("9", "P.A. Familiar + 2 pessoas (5 vidas)", 12790),
]) as OfficialPlan[];

const PRICES = [
  {
    rule: "ESPECIALISTA",
    label: "Consulta com especialista",
    nonSubscriberCents: 14990,
    subscriberCents: 9990,
  },
  {
    rule: "PSICOLOGIA_NUTRICAO",
    label: "Psicologia e Nutrição",
    nonSubscriberCents: 7500,
    subscriberCents: 4990,
  },
];

const ctxOf = (over: Partial<VendaAutonomaContext> = {}): VendaAutonomaContext => ({
  enabled: true,
  client_status: null,
  trial_used: false,
  portal_link_sent: false,
  pending_payment: false,
  hours_since_previous_user: null,
  consultation_prices: PRICES,
  ...over,
});

// Primeira mensagem do disparo (template da campanha MEI, sai antes da conversa).
const DISPARO =
  "Oi! Aqui é a Eva, da MobiMedical. Para MEI: médico por vídeo 24 horas pelo celular, e a primeira consulta é grátis. Posso te contar como funciona?";

// A IA real não roda no teste: quando a camada manda a IA escrever, a resposta simulada segue o
// bloco (termina oferecendo o link). O que importa aqui é o rumo, que é determinístico.
const FAKE_AI = "[IA] Resposta curta seguindo o roteiro. Quer que eu te mande o link do portal?";

type Outcome = "LINK" | "HUMANO" | "SAIR" | null;
type Step = {
  customer: string;
  /** Muda o contexto do banco antes deste turno (ex.: horas sem falar, pagou, cobrança aberta). */
  ctx?: Partial<VendaAutonomaContext>;
};
type Turn = { customer: string; eva: string; stage: string; template: boolean };

function simulate(steps: Step[], start: Partial<VendaAutonomaContext> = {}, name = "Ana") {
  const history: { role: "user" | "assistant"; content: string }[] = [
    { role: "assistant", content: DISPARO },
  ];
  const leadData: Record<string, unknown> = {};
  let ctx = ctxOf(start);
  const turns: Turn[] = [];
  let outcome: Outcome = null;
  for (const step of steps) {
    if (step.ctx) ctx = { ...ctx, ...step.ctx };
    if (isInboundOptoutRequest(step.customer)) {
      turns.push({
        customer: step.customer,
        eva: "(descadastro: nada mais é enviado)",
        stage: "opt_out",
        template: true,
      });
      outcome = "SAIR";
      break;
    }
    const previousAssistant = [...history].reverse().find((m) => m.role === "assistant")!.content;
    const earlierUserMessages = history.filter((m) => m.role === "user").map((m) => m.content);
    const base = planAdLeadTurn(
      { message: step.customer, previousAssistant, earlierUserMessages, messageHasCpf: false },
      { clinicEnabled: true, prontoEnabled: true, magicLinkEnabled: true },
      null,
    );
    const venda = planVendaAutonomaTurn(
      base,
      {
        message: step.customer,
        previousAssistant,
        earlierUserMessages,
        leadData: { ...leadData, ...base.leadFields },
        plans: OFFICIAL,
        contactFirstName: name,
      },
      ctx,
    );
    Object.assign(leadData, venda.turn.leadFields, venda.leadFields ?? {});
    const fake =
      venda.turn.forcedMarker === "TRANSFER_LEAD"
        ? "[IA] Vou chamar um consultor da equipe para montar o plano da sua empresa."
        : venda.stage === "client"
          ? "[IA] Que bom! Seu plano está ativo; quando precisar de médico, é só pedir por aqui."
          : FAKE_AI;
    let reply = venda.templateReply ?? fake;
    reply = applyForcedMarker(reply, venda.turn.forcedMarker);
    const transfer = reply.includes("TRANSFER_LEAD") || decideSalesRoute(leadData).transfer;
    let eva = reply.replace(/TRANSFER_LEAD/g, "").trim();
    if (/^[ \t]*OPEN_EVA_PATIENT_REGISTRATION[ \t]*$/m.test(reply) && !transfer) {
      // Mesmo texto do process-message (a frase muda para quem já fez a consulta ou já pagou).
      eva = `${portalLinkLead(ctx) ?? "Pelo link abaixo você faz seu cadastro e a primeira consulta grátis, e depois pode escolher seu plano:"}\nhttps://paciente.exemplo/entrada-clinica?challenge=teste`;
      outcome = "LINK";
      ctx = { ...ctx, portal_link_sent: true };
    }
    if (transfer) {
      outcome = "HUMANO";
      eva = `${eva || "Vou chamar um consultor."} (passa para o consultor)`;
    }
    history.push({ role: "user", content: step.customer }, { role: "assistant", content: eva });
    turns.push({
      customer: step.customer,
      eva,
      stage: venda.stage,
      template: Boolean(venda.templateReply),
    });
    if (transfer) break;
  }
  return { turns, outcome, leadData };
}

const SCENARIOS: {
  name: string;
  steps: Step[];
  start?: Partial<VendaAutonomaContext>;
  expected: Outcome;
}[] = [
  { name: "1. Aceita de primeira", steps: [{ customer: "sim" }], expected: "LINK" },
  {
    name: "2. Pergunta preço",
    steps: [{ customer: "quanto custa?" }, { customer: "só pra mim" }, { customer: "pode mandar" }],
    expected: "LINK",
  },
  {
    name: "3. Objeção de preço",
    steps: [{ customer: "oi" }, { customer: "achei caro" }, { customer: "pode mandar o link" }],
    expected: "LINK",
  },
  {
    name: "4. Já tenho plano",
    steps: [{ customer: "já tenho plano de saúde" }, { customer: "pode mandar" }],
    expected: "LINK",
  },
  {
    name: "5. Família 3 vidas",
    steps: [
      { customer: "oi" },
      { customer: "minha família" },
      { customer: "3" },
      { customer: "sim" },
    ],
    expected: "LINK",
  },
  {
    name: "6. Empresa 6 vidas vai para humano",
    steps: [{ customer: "tenho uma empresa com 6 funcionários" }],
    expected: "HUMANO",
  },
  { name: "7. SAIR", steps: [{ customer: "oi" }, { customer: "SAIR" }], expected: "SAIR" },
  {
    name: "8. Some e volta",
    steps: [
      { customer: "oi" },
      { customer: "oi", ctx: { hours_since_previous_user: COMEBACK_HOURS + 30 } },
      { customer: "sim" },
    ],
    expected: "LINK",
  },
  {
    name: "9. Paga (volta depois do pagamento)",
    steps: [
      { customer: "quero a consulta grátis" },
      {
        customer: "obrigada, já paguei",
        ctx: { client_status: "PAGANTE", hours_since_previous_user: 2 },
      },
    ],
    expected: "LINK",
  },
  {
    name: "10. Não paga (cobrança aberta e retomada)",
    steps: [
      { customer: "quero contratar" },
      { customer: "oi", ctx: { pending_payment: true, hours_since_previous_user: 26 } },
      { customer: "sim" },
    ],
    expected: "LINK",
  },
  {
    name: "11. MEI pergunta como funciona",
    steps: [{ customer: "sou MEI, como funciona?" }, { customer: "pode mandar" }],
    expected: "LINK",
  },
  {
    name: "12. Fez a consulta grátis e não assinou",
    start: { trial_used: true, client_status: "DEGUSTACAO" },
    steps: [{ customer: "oi" }, { customer: "sim" }],
    expected: "LINK",
  },
];

describe("venda autônoma MEI/PF: roteiros simulados", () => {
  const results = SCENARIOS.map((s) => ({ ...s, run: simulate(s.steps, s.start) }));

  it.each(results.map((r) => [r.name, r] as const))("%s", (_name, r) => {
    expect(r.run.outcome).toBe(r.expected);
  });

  it("taxa de roteiros que fecham sozinhos (link do portal sem humano)", () => {
    const sellable = results.filter((r) => r.expected === "LINK");
    const closed = sellable.filter((r) => r.run.outcome === "LINK");
    expect(closed.length).toBe(sellable.length);
    if (process.env.VENDA_TRANSCRIPT === "1") {
      for (const r of results) {
        console.log(`\n### ${r.name} → ${r.run.outcome}`);
        for (const t of r.run.turns)
          console.log(
            `- Cliente: ${t.customer}\n  Eva [${t.stage}${t.template ? ", pronta" : ""}]: ${t.eva.replace(/\n/g, " ")}`,
          );
      }
    }
  });
});

describe("venda autônoma: regras", () => {
  const base = (message: string, previousAssistant = DISPARO, earlier: string[] = []) =>
    planAdLeadTurn(
      { message, previousAssistant, earlierUserMessages: earlier, messageHasCpf: false },
      { clinicEnabled: true, prontoEnabled: true, magicLinkEnabled: true },
      null,
    );
  const run = (
    message: string,
    ctx: VendaAutonomaContext | null,
    previous = DISPARO,
    earlier: string[] = [],
  ) =>
    planVendaAutonomaTurn(
      base(message, previous, earlier),
      {
        message,
        previousAssistant: previous,
        earlierUserMessages: earlier,
        leadData: {},
        plans: OFFICIAL,
      },
      ctx,
    );

  it("flag desligada (sem contexto) não muda nada", () => {
    const b = base("quanto custa?");
    const r = run("quanto custa?", null);
    expect(r.stage).toBe("off");
    expect(r.turn).toEqual(b);
    expect(r.templateReply).toBeNull();
  });

  it("emergência, pedido de pessoa e pronto atendimento seguem o roteador", () => {
    expect(run("estou com dor no peito", ctxOf()).stage).toBe("router");
    expect(run("quero falar com um atendente", ctxOf()).turn.forcedMarker).toBe("TRANSFER_LEAD");
    expect(run("preciso de um médico agora", ctxOf()).stage).toBe("router");
  });

  it("preço vem só da tabela oficial; sem tabela, a IA não recebe preço inventado", () => {
    const r = run("quanto custa?", ctxOf());
    expect(r.templateReply).toContain("R$ 39,90");
    const none = planVendaAutonomaTurn(
      base("quanto custa?"),
      { message: "quanto custa?", earlierUserMessages: [], leadData: {}, plans: null },
      ctxOf({ consultation_prices: [] }),
    );
    expect(none.templateReply).toBeNull();
    expect(none.turn.promptBlock).not.toMatch(/R\$/);
  });

  it("objeção usa a resposta aprovada, a tabela única de consulta e nunca desconto", () => {
    const r = run("achei caro", ctxOf(), "Oi", ["oi"]);
    expect(r.stage).toBe("objection");
    expect(r.turn.promptBlock).toContain("R$ 149,90 avulsa");
    expect(r.turn.promptBlock).toContain("R$ 99,90 para assinante");
    expect(r.turn.promptBlock).toContain(VENDA_AUTONOMA_RULES);
    expect(r.turn.promptBlock).toMatch(/Nunca ofereça desconto/);
  });

  it("coleta mínima: o roteiro proíbe pedir CPF, nome ou pagamento no WhatsApp", () => {
    expect(VENDA_AUTONOMA_RULES).toMatch(/Nunca peça CPF, nome, e-mail/);
  });

  it("quem já é cliente ou cancelou não recebe oferta", () => {
    for (const status of ["PAGANTE", "CANCELADO", "DEPENDENTE"]) {
      const r = run("oi", ctxOf({ client_status: status }), "Oi", ["oi"]);
      expect(r.stage).toBe("client");
      expect(r.templateReply).toBeNull();
      expect(r.turn.forcedMarker).toBeNull();
    }
  });

  it("retomada: link anterior expirado é oferecido de novo; cobrança aberta lembra o Financeiro", () => {
    const back = run("oi", ctxOf({ hours_since_previous_user: 20, portal_link_sent: true }), "Oi", [
      "oi",
    ]);
    expect(back.templateReply).toBe(TEMPLATE_COMEBACK_LINK);
    const back2 = run("oi", ctxOf({ hours_since_previous_user: 20 }), "Oi", ["oi"]);
    expect(back2.templateReply).toBe(TEMPLATE_COMEBACK);
    const pend = run("oi", ctxOf({ pending_payment: true }), "Oi", ["oi"]);
    expect(pend.templateReply).toBe(TEMPLATE_PENDING_PAYMENT);
  });

  it("família sem número pergunta quantas pessoas; link sai pronto com o marcador", () => {
    const opening = "Oi! ... É só para você ou também para sua família?";
    expect(run("minha família", ctxOf(), opening, ["oi"]).templateReply).toBe(
      TEMPLATE_ASK_FAMILY_SIZE,
    );
    const link = run("quero contratar", ctxOf());
    expect(link.templateReply).toBe(`${TEMPLATE_LINK}\nOPEN_EVA_PATIENT_REGISTRATION`);
  });

  it("áudio nunca recebe resposta pronta", () => {
    const r = planVendaAutonomaTurn(
      base("quanto custa?"),
      {
        message: "quanto custa?",
        earlierUserMessages: [],
        leadData: {},
        plans: OFFICIAL,
        incomingWasAudio: true,
      },
      ctxOf(),
    );
    expect(r.templateReply).toBeNull();
  });
});

describe("venda autônoma: texto do link", () => {
  it("não promete consulta grátis a quem já fez ou já começou a pagar", () => {
    expect(portalLinkLead(null)).toBeNull();
    expect(portalLinkLead(ctxOf())).toBeNull();
    expect(portalLinkLead(ctxOf({ pending_payment: true }))).toMatch(/aba Financeiro/);
    expect(portalLinkLead(ctxOf({ trial_used: true }))).not.toMatch(/grátis/);
  });
});

describe("venda autônoma: roteiro B2B (empresa)", () => {
  const b2b = (message: string, previous = DISPARO, earlier: string[] = []) => {
    const base = planAdLeadTurn(
      { message, previousAssistant: previous, earlierUserMessages: earlier, messageHasCpf: false },
      { clinicEnabled: true, prontoEnabled: true, magicLinkEnabled: true },
      null,
    );
    return planVendaAutonomaTurn(
      base,
      {
        message,
        previousAssistant: previous,
        earlierUserMessages: earlier,
        leadData: {},
        plans: OFFICIAL,
      },
      ctxOf(),
    );
  };

  it("empresa recebe o argumento NR-1 e nunca o plano familiar", () => {
    const r = b2b("tenho uma empresa");
    expect(r.stage).toBe("b2b_opening");
    expect(r.templateReply).toContain("NR-1");
    expect(r.templateReply).not.toMatch(/famíli/i);
  });

  it("MEI continua no roteiro do empreendedor e da família", () => {
    const r = b2b("sou MEI, tenho interesse");
    expect(r.stage).not.toMatch(/^b2b/);
  });

  it("NR-1 é 'em breve': sem preço e sem dizer que o plano cumpre a norma", () => {
    const r = b2b("vocês fazem NR-1 para minha empresa?");
    expect(r.stage).toBe("b2b_nr1");
    expect(r.templateReply).toContain("em breve");
    expect(r.templateReply).not.toMatch(/R\$|cumpre/);
  });

  it("empresa com 5 vidas ou mais segue para o vendedor", () => {
    const r = b2b("minha empresa tem 5 funcionários");
    expect(r.turn.forcedMarker).toBe("TRANSFER_LEAD");
  });

  it("preço da empresa é por vida, da tabela oficial", () => {
    const r = b2b("tenho empresa com 3 colaboradores");
    expect(r.templateReply).toContain("Empresa 3 vidas");
    expect(r.templateReply).toContain("R$ 119,70");
  });
});
