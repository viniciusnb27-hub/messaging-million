import { describe, expect, it } from "vitest";
import {
  ROBOTS,
  countOrDash,
  formatCents,
  isRobotKey,
  parseOverview,
  parseRobotDetail,
  parseRuntime,
  parseSupervisorSummary,
  robotErrorText,
  robotStatusLabel,
  textLabel,
  unknownVariables,
} from "@/lib/eva/agentes-unificados";

const FIRST_TEXT = ["lead_no_reply", "1"].join(".");

describe("agentes unificados: catálogo", () => {
  it("tem os seis robôs pedidos e nenhum texto com 'Funil'", () => {
    expect(ROBOTS.map((r) => r.key)).toEqual([
      "followup",
      "cobranca",
      "pos_consulta",
      "conciliacao",
      "humano_b2b",
      "supervisor",
    ]);
    const all = JSON.stringify(ROBOTS);
    expect(all).not.toMatch(/Funil/);
    expect(isRobotKey("followup")).toBe(true);
    expect(isRobotKey("a1b2")).toBe(false);
  });

  it("robôs de texto pronto não gastam IA e só os que enviam mensagem têm voz", () => {
    const by = Object.fromEntries(ROBOTS.map((r) => [r.key, r]));
    expect(by.followup.usesAi).toBe(false);
    expect(by.followup.sendsMessages).toBe(true);
    expect(by.supervisor.usesAi).toBe(true);
    expect(by.supervisor.sendsMessages).toBe(false);
    expect(by.conciliacao.hasTexts).toBe(false);
  });
});

describe("agentes unificados: leitura do banco", () => {
  it("lê o resumo e usa os padrões econômicos quando falta runtime", () => {
    const ov = parseOverview({
      voice_flag: false,
      robots: [
        { key: "followup", enabled: false, sent_today: 3, conversations_today: 2, runtime: {} },
        { key: "humano_b2b", enabled: null, conversations_today: 1 },
        { key: "desconhecido", enabled: true },
      ],
      agents: [{ id: "a1", conversations_today: 5, sales_today: 1, ai_cost_cents_today: 250 }],
    });
    expect(ov.voiceFlag).toBe(false);
    expect(ov.robots).toHaveLength(2);
    expect(ov.robots[0].enabled).toBe(false);
    expect(ov.robots[1].enabled).toBeNull();
    expect(ov.robots[0].runtime).toEqual({
      aiModel: "gpt-6-luna",
      maxTokens: 400,
      voiceEnabled: false,
    });
    expect(ov.agents[0].today).toEqual({ conversas: 5, vendas: 1, custoCents: 250, extra: null });
  });

  it("não quebra com lixo", () => {
    expect(parseOverview(null)).toEqual({
      robots: [],
      agents: [],
      voiceFlag: false,
      publicosFlag: false,
    });
    expect(parseRuntime("x").aiModel).toBe("gpt-6-luna");
  });

  it("lê o detalhe do robô", () => {
    const d = parseRobotDetail({
      robot: "followup",
      enabled: false,
      texts: [{ key: FIRST_TEXT, body: "Oi{{nome}}!", custom: true }, { body: "sem chave" }],
      settings: { business_start: "09:00", business_end: "19:00", max_per_chip_day: 30 },
      versions: [{ version: 2, note: "ajuste", created_at: "2026-10-28T12:00:00Z" }],
    });
    expect(d.texts).toHaveLength(1);
    expect(d.texts[0].custom).toBe(true);
    expect(d.settings.maxPerChipDay).toBe(30);
    expect(d.versions[0]).toEqual({
      version: 2,
      note: "ajuste",
      createdAt: "2026-10-28T12:00:00Z",
    });
  });

  it("aceita os dois nomes de campo do resumo do Supervisor", () => {
    expect(
      parseSupervisorSummary({
        ligado: true,
        checagens_hoje: 24,
        problemas_abertos: 3,
        corrigidos: 2,
      }),
    ).toEqual({ enabled: true, checksToday: 24, openIssues: 3, fixed: 2 });
    expect(parseSupervisorSummary({ enabled: false, checks_today: 1 })).toEqual({
      enabled: false,
      checksToday: 1,
      openIssues: null,
      fixed: null,
    });
    expect(parseSupervisorSummary(undefined).enabled).toBeNull();
  });
});

describe("agentes unificados: textos", () => {
  it("rotula em português", () => {
    expect(textLabel("lead_no_reply.2")).toBe("Lead sem resposta, passo 2");
    expect(textLabel("dunning.D0")).toBe("No dia do vencimento");
    expect(textLabel("satisfaction_survey")).toMatch(/satisfação/);
  });

  it("acha variáveis desconhecidas", () => {
    const allowed = ["nome", "link"];
    expect(unknownVariables("Oi{{nome}} {{link}}", allowed)).toEqual([]);
    expect(unknownVariables("Oi{{name}} {{name}} {{valor}}", allowed)).toEqual(["name", "valor"]);
  });

  it("traduz erros do banco e formata números", () => {
    expect(robotErrorText(new Error("robot_window_8_20"))).toMatch(/8h e 20h/);
    expect(robotErrorText(new Error("outra coisa"))).toMatch(/Tente de novo/);
    expect(formatCents(null)).toBe("—");
    expect(formatCents(250)).toMatch(/2,50/);
    expect(countOrDash(null)).toBe("—");
    expect(countOrDash(0)).toBe("0");
    expect(robotStatusLabel(null)).toBe("Sempre ativo");
    expect(robotStatusLabel(true)).toBe("Ligado");
    expect(robotStatusLabel(false)).toBe("Desligado");
  });
});

describe("agentes unificados: grupos e públicos", () => {
  it("robôs de pós-venda e suporte ficam no grupo certo e nenhum é de venda", () => {
    const by = Object.fromEntries(ROBOTS.map((r) => [r.key, r.group]));
    expect(by).toEqual({
      followup: "pos_venda",
      cobranca: "pos_venda",
      pos_consulta: "pos_venda",
      conciliacao: "pos_venda",
      supervisor: "suporte",
      humano_b2b: "suporte",
    });
  });

  it("lê role_group, publicos, metrics_7d e publicos_flag", () => {
    const ov = parseOverview({
      publicos_flag: true,
      agents: [
        {
          id: "a1",
          role_group: "venda",
          publicos: [{ id: "p1", nome: "MEI" }, { id: "", nome: "x" }, { nome: "sem id" }],
          metrics_7d: { enviadas: 10, respostas: 4, vendas: 1, sair: 2, custo_cents: 350 },
        },
        { id: "a2", role_group: "grupo_invalido" },
      ],
    });
    expect(ov.publicosFlag).toBe(true);
    expect(ov.agents[0].roleGroup).toBe("venda");
    expect(ov.agents[0].publicos).toEqual([{ id: "p1", nome: "MEI" }]);
    expect(ov.agents[0].metrics7d).toEqual({
      enviadas: 10,
      respostas: 4,
      vendas: 1,
      sair: 2,
      custoCents: 350,
    });
    expect(ov.agents[1].roleGroup).toBeNull();
  });

  it("sem os campos novos devolve valores vazios e não quebra", () => {
    const ov = parseOverview({ agents: [{ id: "a1" }] });
    expect(ov.publicosFlag).toBe(false);
    expect(ov.agents[0].roleGroup).toBeNull();
    expect(ov.agents[0].publicos).toEqual([]);
    expect(ov.agents[0].metrics7d.enviadas).toBeNull();
    expect(parseOverview(null).agents).toEqual([]);
  });
});
