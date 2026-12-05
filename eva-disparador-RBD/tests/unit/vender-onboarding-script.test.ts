import { describe, expect, it } from "vitest";
import { SALE_ORIGINS } from "@/lib/eva/vender/contract";
import {
  AGENT_J_EVENTS,
  AGENT_J_SYSTEM_PROMPT,
  agentJEntry,
  auditMessage,
  auditMessageWithLink,
  branchOutcome,
  detectReplyBranch,
  firstNameOf,
  formatCentsBRL,
  isNoReply,
  mobiPedidosUrls,
  nextMissingField,
  noReplyCockpitLabel,
  notRecognizedCockpitLabel,
  onboardingSteps,
  renderMessage,
  type BranchId,
  type OnboardingScriptVars,
} from "@/lib/eva/vender/onboarding-script";

const base: OnboardingScriptVars = {
  origin: "seller_portal",
  customerName: "ana paula souza",
  sellerName: "Carlos",
  channelName: null,
  productCode: "MOBIMEDICAL",
  planCode: "FAMILY",
  planLabel: "Familiar",
  monthlyCents: 8990,
  paymentMethod: "pix",
  accessUrl: null,
  panelUrl: null,
  storeUrl: null,
};

const pedidos: OnboardingScriptVars = {
  ...base,
  productCode: "MOBIPEDIDOS",
  planCode: "COMPLETO",
  planLabel: "Completo",
  monthlyCents: 9990,
};

const ALL_BRANCHES: BranchId[] = [
  "confirmed",
  "denied",
  "not_recognized",
  "plan_change",
  "price_question",
  "fine_question",
  "unclear",
  "no_reply",
  "opt_out",
  "health_emergency",
  "human_requested",
];

const text = (v: OnboardingScriptVars) => {
  const m = auditMessage(v);
  return m ? renderMessage(m) : null;
};

describe("formatação", () => {
  it("formata centavos em reais", () => {
    expect(formatCentsBRL(3990)).toBe("R$ 39,90");
    expect(formatCentsBRL(5)).toBe("R$ 0,05");
    expect(formatCentsBRL(199000)).toBe("R$ 1.990,00");
    expect(formatCentsBRL(-10)).toBe("R$ 0,00");
    expect(formatCentsBRL(Number.NaN)).toBe("R$ 0,00");
  });

  it("pega o primeiro nome", () => {
    expect(firstNameOf("  ana paula ")).toBe("Ana");
    expect(firstNameOf("")).toBe("");
  });
});

describe("entrada da auditoria", () => {
  it("venda do WhatsApp da Eva não dispara nada", () => {
    expect(agentJEntry({ origin: "whatsapp_eva", monthlyCents: 8990 })).toBe("none");
    expect(auditMessage({ ...base, origin: "whatsapp_eva" })).toBeNull();
  });

  it("plano grátis só recebe boas-vindas", () => {
    const free = { ...pedidos, planLabel: "Free", monthlyCents: 0 };
    expect(agentJEntry(free)).toBe("welcome_only");
    expect(auditMessage(free)).toBeNull();
    expect(renderMessage(onboardingSteps(free)[0].message)).not.toContain("Pagamento confirmado");
  });

  it("toda origem diferente de whatsapp_eva tem auditoria com 3 linhas, SIM, NÃO RECONHEÇO e SAIR", () => {
    for (const origin of SALE_ORIGINS.filter((o) => o !== "whatsapp_eva")) {
      const m = auditMessage({ ...base, origin });
      expect(m).not.toBeNull();
      expect(m!.length).toBe(3);
      const t = renderMessage(m!);
      expect(t).toContain("Familiar");
      expect(t).toContain("R$ 89,90 por mês");
      expect(t).toContain("pago por PIX");
      expect(t).toContain("SIM");
      expect(t).toContain("NÃO RECONHEÇO");
      expect(t).toContain("SAIR");
    }
  });
});

describe("auditoria por origem", () => {
  it("portal do vendedor diz o nome do vendedor", () => {
    expect(text(base)).toContain("com Carlos o plano Familiar");
    expect(text(base)).toContain("Oi, Ana! Aqui é a Eva, da MobiMedical");
  });

  it("campo fala do atendimento presencial", () => {
    expect(text({ ...base, origin: "field_sale" })).toContain("atendimento presencial");
  });

  it("API de parceiro usa o nome do parceiro; sem nome, 'pela Yatta'", () => {
    const partner = { ...base, origin: "partner_api" as const, sellerName: null };
    expect(text({ ...partner, channelName: "Clube Saúde" })).toContain("por meio de Clube Saúde");
    expect(text(partner)).toContain("pela Yatta");
  });

  it("venda manual sem vendedor e importação usam 'pela Yatta'", () => {
    expect(text({ ...base, origin: "manual", sellerName: null })).toContain("pela Yatta");
    expect(text({ ...base, origin: "import", sellerName: null })).toContain("pela Yatta");
  });

  it("fatura mensal aparece como forma de pagamento", () => {
    expect(text({ ...base, paymentMethod: "invoice" })).toContain("pago por fatura mensal");
  });

  it("sem nome não deixa vírgula sobrando", () => {
    expect(text({ ...base, customerName: "" })).toMatch(/^Oi! Aqui é a Eva/);
  });
});

describe("onboarding por produto", () => {
  it("MobiMedical Familiar: portal, pronto atendimento, 2 dependentes, fidelidade e 7 dias", () => {
    const steps = onboardingSteps(base);
    expect(steps.map((s) => s.id)).toEqual([
      "welcome",
      "first_access",
      "urgent_care",
      "dependents",
      "fidelity",
      "next_steps",
    ]);
    const all = steps.map((s) => renderMessage(s.message)).join("\n");
    expect(all).toContain("https://paciente.yattatecnologia.com");
    expect(all).toContain("CPF");
    expect(all).toContain("192");
    expect(all).toContain("mais 2 pessoas");
    expect(all).toContain("12 meses");
    expect(all).toContain("7 dias");
  });

  it("MobiMedical Individual não fala de dependentes; Duplo fala de 1 pessoa", () => {
    expect(
      onboardingSteps({ ...base, planCode: "INDIVIDUAL" }).some((s) => s.id === "dependents"),
    ).toBe(false);
    const dual = onboardingSteps({ ...base, planCode: "DUAL", planLabel: "Duplo" });
    expect(renderMessage(dual.find((s) => s.id === "dependents")!.message)).toContain(
      "mais 1 pessoa",
    );
  });

  it("MobiMedical empresa: vidas e sem arrependimento de 7 dias", () => {
    const steps = onboardingSteps({ ...base, planCode: "COMPANY_LIVES" });
    expect(steps.some((s) => s.id === "company_lives")).toBe(true);
    expect(renderMessage(steps.find((s) => s.id === "fidelity")!.message)).not.toContain("7 dias");
  });

  it("MobiPedidos: entrar em /auth, cardápio, pedidos e sem fidelidade", () => {
    const steps = onboardingSteps({
      ...pedidos,
      storeUrl: "https://pedidos.yattatecnologia.com/store/pizzaria",
    });
    expect(steps.map((s) => s.id)).toEqual([
      "welcome",
      "first_access",
      "menu",
      "first_order",
      "plan_rules",
      "next_steps",
    ]);
    const all = steps.map((s) => renderMessage(s.message)).join("\n");
    expect(all).toContain("https://pedidos.yattatecnologia.com/auth");
    expect(all).toContain("https://pedidos.yattatecnologia.com/admin/menu");
    expect(all).toContain("https://pedidos.yattatecnologia.com/ops/orders");
    expect(all).toContain("/store/pizzaria");
    expect(all).toContain("não tem fidelidade");
  });

  it("panelUrl troca o domínio de todos os endereços do MobiPedidos", () => {
    expect(mobiPedidosUrls("https://novo.exemplo/admin").menu).toBe(
      "https://novo.exemplo/admin/menu",
    );
    expect(mobiPedidosUrls("invalido").auth).toBe("https://pedidos.yattatecnologia.com/auth");
  });

  it("FreeMobi: só boas-vindas e próximos passos; sem vendedor fala 'Nossa equipe'", () => {
    const fm = { ...base, productCode: "FREEMOBI" as const, planCode: "X", planLabel: "Básico" };
    const steps = onboardingSteps(fm);
    expect(steps.map((s) => s.id)).toEqual(["welcome", "next_steps"]);
    expect(renderMessage(steps[1].message)).toContain("Carlos");
    expect(renderMessage(onboardingSteps({ ...fm, sellerName: null })[1].message)).toMatch(
      /^Nossa equipe/,
    );
  });

  it("toda mensagem tem no máximo 3 linhas e uma pergunta", () => {
    const vars: OnboardingScriptVars[] = [
      base,
      { ...base, planCode: "COMPANY_LIVES", paymentMethod: "invoice" },
      pedidos,
      { ...base, productCode: "FREEMOBI", sellerName: null, origin: "partner_api" },
    ];
    for (const v of vars) {
      const audit = auditMessage(v);
      const messages = [
        ...(audit ? [audit] : []),
        ...onboardingSteps(v).map((s) => s.message),
        ...ALL_BRANCHES.flatMap((b) => branchOutcome(b, v).messages),
      ];
      for (const m of messages) {
        expect(m.length).toBeLessThanOrEqual(3);
        expect((renderMessage(m).match(/\?/g) ?? []).length).toBeLessThanOrEqual(1);
      }
    }
  });
});

describe("coleta de dados", () => {
  it("pede um por vez e nunca CPF", () => {
    expect(nextMissingField("MOBIMEDICAL", {})).toBe("name");
    expect(nextMissingField("MOBIMEDICAL", { name: "Ana", email: " " })).toBe("email");
    expect(nextMissingField("MOBIMEDICAL", { name: "Ana", email: "a@b.c" })).toBe("birth_date");
    expect(nextMissingField("MOBIPEDIDOS", { name: "Ana", email: "a@b.c" })).toBeNull();
  });
});

describe("ramos", () => {
  it("cada ramo registra um evento sale_audit.* conhecido", () => {
    for (const b of ALL_BRANCHES) {
      const event = branchOutcome(b, base).event;
      expect(AGENT_J_EVENTS).toContain(event);
      expect(event.startsWith("sale_audit.")).toBe(true);
    }
  });

  it("não reconheço: alerta para vendedor e supervisor, sem acusar e sem prometer cobrança", () => {
    const out = branchOutcome("not_recognized", base);
    expect(out.event).toBe("sale_audit.not_recognized");
    expect(out.notify).toEqual(["seller", "supervisor"]);
    expect(out.pausesBilling).toBe(false);
    const t = renderMessage(out.messages[0]);
    expect(t).toContain("Nossa equipe vai verificar essa venda");
    expect(t).not.toMatch(/pague|cobran/i);
    expect(t).not.toMatch(/fraude|golpe/i);
  });

  it("negação avisa vendedor e supervisor, encerra e não pausa sozinha a cobrança", () => {
    const out = branchOutcome("denied", base);
    expect(out.event).toBe("sale_audit.denied");
    expect(out.notify).toEqual(["seller", "supervisor"]);
    expect(out.stopsScript).toBe(true);
    expect(out.pausesBilling).toBe(false);
  });

  it("sem resposta não manda mensagem e respeita notify_supervisor", () => {
    expect(branchOutcome("no_reply", base).messages).toEqual([]);
    expect(
      branchOutcome("no_reply", base, { noReplyHours: 24, notifySupervisor: false }).notify,
    ).toEqual(["seller"]);
  });

  it("SAIR depois de confirmar avisa que a contratação continua", () => {
    const after = branchOutcome("opt_out", base, undefined, { alreadyConfirmed: true });
    expect(renderMessage(after.messages[0])).toContain("continua valendo");
    expect(renderMessage(branchOutcome("opt_out", base).messages[0])).not.toContain(
      "continua valendo",
    );
  });

  it("saúde orienta SAMU 192 e passa para o vendedor", () => {
    const out = branchOutcome("health_emergency", base);
    expect(renderMessage(out.messages[0])).toContain("SAMU 192");
    expect(out.handoff).toBe(true);
  });

  it("mudança de plano e pedido de pessoa transferem; sem vendedor fala 'nossa equipe'", () => {
    expect(branchOutcome("plan_change", base).handoff).toBe(true);
    expect(branchOutcome("human_requested", base).event).toBe("sale_audit.handoff_requested");
    expect(
      renderMessage(branchOutcome("human_requested", { ...base, sellerName: null }).messages[0]),
    ).toContain("nossa equipe");
  });

  it("multa do FreeMobi vai para o vendedor", () => {
    const out = branchOutcome("fine_question", { ...base, productCode: "FREEMOBI" });
    expect(out.handoff).toBe(true);
    expect(out.notify).toEqual(["seller"]);
  });

  it("preço repete valor e forma de pagamento e pergunta se pode seguir", () => {
    const out = branchOutcome("price_question", base);
    expect(renderMessage(out.messages[0])).toContain("R$ 89,90");
    expect(renderMessage(out.messages[0])).toContain("PIX");
    expect(renderMessage(out.messages[1])).toContain("?");
  });
});

describe("sem resposta", () => {
  const sentAt = "2026-11-08T10:00:00Z";
  it("vira sem resposta só depois do prazo", () => {
    expect(isNoReply({ sentAt, lastCustomerReplyAt: null, now: "2026-11-09T09:59:00Z" })).toBe(
      false,
    );
    expect(isNoReply({ sentAt, lastCustomerReplyAt: null, now: "2026-11-09T10:00:00Z" })).toBe(
      true,
    );
    expect(
      isNoReply({ sentAt, lastCustomerReplyAt: null, now: "2026-11-08T12:00:00Z", hours: 2 }),
    ).toBe(true);
  });

  it("resposta depois do envio ou data inválida não conta", () => {
    expect(
      isNoReply({
        sentAt,
        lastCustomerReplyAt: "2026-11-08T11:00:00Z",
        now: "2026-11-10T00:00:00Z",
      }),
    ).toBe(false);
    expect(
      isNoReply({
        sentAt,
        lastCustomerReplyAt: "2026-11-07T11:00:00Z",
        now: "2026-11-10T00:00:00Z",
      }),
    ).toBe(true);
    expect(isNoReply({ sentAt: "x", lastCustomerReplyAt: null, now: "2026-11-10T00:00:00Z" })).toBe(
      false,
    );
  });

  it("textos do cockpit", () => {
    const label = noReplyCockpitLabel({
      customerName: "ana",
      sellerName: "Carlos",
      planLabel: "Familiar",
      hours: 48,
    });
    expect(label).toContain("Ana");
    expect(label).toContain("48 horas");
    expect(label).toContain("Carlos");
    expect(
      noReplyCockpitLabel({ customerName: "ana", sellerName: null, planLabel: "Familiar" }),
    ).toContain("24 horas");
    expect(notRecognizedCockpitLabel({ customerName: "ana", planLabel: "Familiar" })).toContain(
      "Possível fraude ou erro",
    );
  });
});

describe("leitura da resposta", () => {
  it.each([
    ["Sim", "confirmed"],
    ["confirmo!", "confirmed"],
    ["Não reconheço", "not_recognized"],
    ["Não fui eu", "not_recognized"],
    ["não comprei nada", "not_recognized"],
    ["não autorizei", "not_recognized"],
    ["não", "denied"],
    ["quero cancelar", "denied"],
    ["quero trocar de plano", "plan_change"],
    ["tem multa?", "fine_question"],
    ["quanto fica?", "price_question"],
    ["SAIR", "opt_out"],
    ["quero falar com uma pessoa", "human_requested"],
    ["estou com dor no peito", "health_emergency"],
    ["hmm", "unclear"],
    ["", "unclear"],
  ] as const)("%s -> %s", (input, branch) => {
    expect(detectReplyBranch(input)).toBe(branch);
  });
});

describe("prompt de sistema", () => {
  it("tem Pode e Nunca, saúde, SAIR e negação", () => {
    expect(AGENT_J_SYSTEM_PROMPT).toContain("## Pode");
    expect(AGENT_J_SYSTEM_PROMPT).toContain("## Nunca");
    expect(AGENT_J_SYSTEM_PROMPT).toContain("SAMU 192");
    expect(AGENT_J_SYSTEM_PROMPT).toContain("TRANSFER_LEAD");
    expect(AGENT_J_SYSTEM_PROMPT).toContain("quero cancelar");
    expect(AGENT_J_SYSTEM_PROMPT).toContain("https://pedidos.yattatecnologia.com/auth");
  });
});

describe("auditoria com e sem link (V1.1, flag eva.vender_auditoria_sem_link)", () => {
  it("sem link é a mensagem de sempre: responde SIM, sem URL", () => {
    const t = text(pedidos)!;
    expect(t).not.toContain("http");
    expect(t).toContain("Responda SIM para confirmar ou NÃO RECONHEÇO");
  });

  it("a versão com link mantém 3 linhas, o link, NÃO RECONHEÇO e SAIR, e a mesma venda", () => {
    const m = auditMessageWithLink(pedidos, "https://app.exemplo.test/proposta/abc");
    expect(m).not.toBeNull();
    expect(m!.length).toBe(3);
    const t = renderMessage(m!);
    expect(t).toContain("https://app.exemplo.test/proposta/abc");
    expect(t).toContain("NÃO RECONHEÇO");
    expect(t).toContain("SAIR");
    expect(t).not.toContain("Responda SIM");
    expect(t.split("\n").slice(0, 2)).toEqual(
      renderMessage(auditMessage(pedidos)!).split("\n").slice(0, 2),
    );
  });

  it("origem da Eva e plano grátis não têm nenhuma das duas versões", () => {
    expect(
      auditMessageWithLink({ ...pedidos, origin: "whatsapp_eva" }, "https://x.test/p"),
    ).toBeNull();
    expect(auditMessageWithLink({ ...pedidos, monthlyCents: 0 }, "https://x.test/p")).toBeNull();
  });
});
