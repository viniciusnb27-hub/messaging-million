import { describe, expect, it } from "vitest";
import {
  prepararContextoRenovacaoMensal,
  propostasParaAprovacao,
} from "../../supabase/functions/_shared/mensagensVariadasRenovacao";
import {
  comporMensagem,
  FORMATO_SAUDACAO_EVA,
  type Peca,
} from "../../supabase/functions/_shared/mensagensVariadas";
import { agendarFollowupVariado } from "../../supabase/functions/_shared/mensagensVariadasSchedule";
import { resolveEconomyOpenAiModel } from "../../supabase/functions/_shared/openai-economy";

describe("integração futura da renovação mensal", () => {
  it("prepara o contexto econômico sem executar uma chamada de IA", () => {
    const contexto = prepararContextoRenovacaoMensal({
      segmentos: ["mei_beleza", "mei_beleza", "b2b_saloes"],
      pecasVencedoras: [
        {
          segmento: "mei_beleza",
          etapa: "abertura",
          parte: "gancho",
          texto: "Você atende clientes no bairro.",
        },
      ],
    });

    expect(contexto).toEqual({
      modelo: resolveEconomyOpenAiModel(),
      periodicidade: "mensal",
      destino: "aguardando_aprovacao",
      segmentos: ["mei_beleza", "b2b_saloes"],
      pecasVencedoras: [
        {
          segmento: "mei_beleza",
          etapa: "abertura",
          parte: "gancho",
          texto: "Você atende clientes no bairro.",
        },
      ],
    });
  });

  it("coloca propostas recebidas na fila de aprovação, sem aprová-las", () => {
    const pecas = propostasParaAprovacao([
      {
        produto: "mobimedical",
        segmento: "b2b_saloes",
        etapa: "pos_resposta",
        parte: "beneficio",
        texto: "Você e seus colaboradores consultam por vídeo.",
        fatos: ["atividade", "atividade"],
      },
    ]);

    expect(pecas).toEqual([
      {
        produto: "mobimedical",
        segmento: "b2b_saloes",
        etapa: "pos_resposta",
        parte: "beneficio",
        texto: "Você e seus colaboradores consultam por vídeo.",
        fatos: ["atividade"],
        status: "aguardando_aprovacao",
        origem: "luna",
      },
    ]);
  });
});

const AGORA_F8 = new Date("2026-11-18T15:00:00.000Z");
const SAUDACOES = [
  "Oi, {primeiro_nome}, tudo bem?",
  "Olá, {primeiro_nome}! Tudo certo?",
  "{saudacao_hora}, {primeiro_nome}!",
  "Oi, tudo bem?",
].map(
  (texto, i): Peca => ({
    id: `s${i}`,
    segmento: "mei_generico",
    etapa: "abertura",
    parte: "saudacao",
    texto,
    fatos: [],
  }),
);
const GANCHOS: Peca[] = [
  {
    id: "g1",
    segmento: "mei_generico",
    etapa: "abertura",
    parte: "gancho",
    texto: "Vi que você trabalha com {atividade}.",
    fatos: ["atividade"],
  },
];

function formato8(razaoSocial: string, marca?: "freemobi", seed = "camp:contato") {
  return comporMensagem({
    lead: { mei: true, razaoSocial, cnae: "5611201", cidade: "Curitiba" },
    agora: AGORA_F8,
    seed,
    pecas: [...SAUDACOES, ...GANCHOS],
    chip: null,
    marca,
    config: { formatosPermitidos: [FORMATO_SAUDACAO_EVA] },
  });
}

describe("formato 8: saudação, depois quem fala", () => {
  it("gera exatamente 2 bolhas, sem dígito, com Eva, marca e SAIR", () => {
    for (let i = 0; i < 40; i++) {
      const r = formato8("RICHARD HANSEL 12345678901", undefined, `c:${i}`);
      expect(r.ok).toBe(true);
      if (!r.ok) continue;
      expect(r.formato).toBe(FORMATO_SAUDACAO_EVA);
      expect(r.bolhas).toHaveLength(2);
      for (const bolha of r.bolhas) expect(bolha).not.toMatch(/\d/);
      expect(r.bolhas[1]).toMatch(/Eva/);
      expect(r.bolhas[1]).toMatch(/MobiMedical/);
      expect(r.bolhas[1]).toMatch(/SAIR/);
      expect(r.texto).not.toMatch(/https?:|www\./i);
    }
  });

  it("nome vindo com CNPJ ou CPF grudado sai sem nome", () => {
    for (const razao of [
      "12.345.678 RICHARD HANSEL 12345678901",
      "12345678 JOAO SILVA",
      "AB1 CARLOS",
    ]) {
      for (let i = 0; i < 20; i++) {
        const r = formato8(razao, undefined, `c:${i}`);
        expect(r.ok).toBe(true);
        if (!r.ok) continue;
        expect(r.nomeUsado).toBe(false);
        expect(r.bolhas[0]).not.toMatch(/Richard|Joao|João|Carlos/i);
        expect(r.bolhas[0]).not.toMatch(/,\s*[!?,]/);
      }
    }
  });

  it("nome limpo entra na saudação", () => {
    const usos = Array.from({ length: 40 }, (_, i) =>
      formato8("RICHARD HANSEL 12345678901", undefined, `c:${i}`),
    ).filter((r) => r.ok && r.bolhas[0].includes("Richard"));
    expect(usos.length).toBeGreaterThan(0);
  });

  it("usa a marca FreeMobi quando pedida", () => {
    const r = formato8("MARIA SOUZA 12345678901", "freemobi");
    expect(r.ok).toBe(true);
    if (r.ok) {
      expect(r.bolhas[1]).toMatch(/FreeMobi/);
      expect(r.bolhas[1]).not.toMatch(/MobiMedical/);
    }
  });

  it("não é sorteado sem forçar o formato", () => {
    for (let i = 0; i < 30; i++) {
      const r = comporMensagem({
        lead: { mei: true, razaoSocial: "RICHARD HANSEL 1", cnae: "5611201" },
        agora: AGORA_F8,
        seed: `x:${i}`,
        pecas: [...SAUDACOES, ...GANCHOS],
        chip: null,
      });
      if (r.ok) expect(r.formato).not.toBe(FORMATO_SAUDACAO_EVA);
    }
  });

  it("nenhum follow-up é agendado", () => {
    expect(agendarFollowupVariado(FORMATO_SAUDACAO_EVA, AGORA_F8, 24)).toBeNull();
    expect(agendarFollowupVariado(FORMATO_SAUDACAO_EVA, AGORA_F8, 72)).toBeNull();
    expect(agendarFollowupVariado(1, AGORA_F8, 24)).toBeInstanceOf(Date);
  });
});

describe("lista de variáveis permitidas", () => {
  const base = { segmento: "mei_generico", etapa: "abertura" as const };
  const pecas: Peca[] = [
    ...SAUDACOES,
    {
      ...base,
      id: "ok",
      parte: "gancho",
      texto: "Vi que você trabalha com {atividade}.",
      fatos: ["atividade"],
    },
    {
      ...base,
      id: "ifood",
      parte: "gancho",
      texto: "Vi que vocês estão no iFood.",
      fatos: ["ifood"],
    },
    {
      ...base,
      id: "anos",
      parte: "gancho",
      texto: "Vi que você tem {anos_empresa} de empresa.",
      fatos: [],
    },
    {
      ...base,
      id: "tempo",
      parte: "gancho",
      texto: "Vi que a empresa tem história.",
      fatos: ["tempo"],
    },
    { ...base, id: "novo", parte: "gancho", texto: "Vi que a empresa é novinha.", fatos: ["novo"] },
    {
      ...base,
      id: "aniv",
      parte: "gancho",
      texto: "Parabéns pelo aniversário da empresa.",
      fatos: ["aniversario"],
    },
    {
      ...base,
      id: "dois",
      parte: "gancho",
      texto: "Vi {atividade} {bairro_ou_cidade}.",
      fatos: ["atividade", "lugar"],
    },
    { ...base, id: "p", parte: "pergunta", texto: "Posso te explicar rapidinho?", fatos: [] },
  ];

  it("nunca escolhe peça com tempo, novo, aniversário, anos ou 2 detalhes, mesmo com data_abertura", () => {
    const proibidas = new Set(["anos", "tempo", "novo", "aniv", "dois"]);
    for (let i = 0; i < 60; i++) {
      const r = comporMensagem({
        lead: {
          mei: true,
          razaoSocial: "RICHARD HANSEL 12345678901",
          cnae: "5611201",
          cidade: "Curitiba",
          dataAbertura: "2026-03-10",
          temIfood: true,
        },
        agora: AGORA_F8,
        seed: `p:${i}`,
        pecas,
        chip: null,
      });
      if (!r.ok) continue;
      for (const id of r.pecaIds) expect(proibidas.has(id)).toBe(false);
      expect(r.texto).not.toMatch(/\d/);
    }
  });

  it("gancho iFood só entra quando tem_ifood é true", () => {
    const usos = (temIfood: boolean) =>
      Array.from({ length: 60 }, (_, i) =>
        comporMensagem({
          lead: { mei: true, razaoSocial: "RICHARD HANSEL 1", cnae: "5611201", temIfood },
          agora: AGORA_F8,
          seed: `i:${i}`,
          pecas,
          chip: null,
          config: { formatosPermitidos: [FORMATO_SAUDACAO_EVA] },
        }),
      ).filter((r) => r.ok && r.pecaIds.includes("ifood"));
    expect(usos(true).length).toBeGreaterThan(0);
    expect(usos(false)).toHaveLength(0);
  });
});

describe("primeiro_nome do metadata manda sobre a razão social", () => {
  function saudacoes(primeiroNome: string | null | undefined) {
    return Array.from({ length: 30 }, (_, i) =>
      comporMensagem({
        lead: {
          mei: true,
          razaoSocial: "GUIA SABORES RESTAURANTE LTDA",
          ...(primeiroNome === undefined ? {} : { primeiroNome }),
        },
        agora: AGORA_F8,
        seed: `n:${i}`,
        pecas: SAUDACOES,
        chip: null,
        config: { formatosPermitidos: [FORMATO_SAUDACAO_EVA] },
      }),
    ).flatMap((r) => (r.ok ? [r] : []));
  }

  it("null explícito: saudação sem nome, sem recalcular", () => {
    const rs = saudacoes(null);
    expect(rs.length).toBeGreaterThan(0);
    for (const r of rs) {
      expect(r.nomeUsado).toBe(false);
      expect(r.bolhas[0]).not.toMatch(/Guia/i);
    }
  });

  it("valor com dígito ou símbolo: sem nome", () => {
    for (const r of saudacoes("Guia2")) expect(r.nomeUsado).toBe(false);
  });

  it("string só com letras: usa", () => {
    expect(saudacoes("Richard").some((r) => r.bolhas[0].includes("Richard"))).toBe(true);
  });

  it("chave ausente: recalcula pela razão social", () => {
    expect(saudacoes(undefined).some((r) => r.bolhas[0].includes("Guia"))).toBe(true);
  });
});

describe("revisão do PR: marca, lead genérico, lugar e blast", () => {
  const PECAS_1_7: Peca[] = [
    ...SAUDACOES,
    {
      segmento: "mei_generico",
      etapa: "abertura",
      id: "g",
      parte: "gancho",
      texto: "Vi que você trabalha com {atividade}.",
      fatos: ["atividade"],
    },
    {
      segmento: "mei_generico",
      etapa: "abertura",
      id: "p",
      parte: "pergunta",
      texto: "Posso te explicar rapidinho?",
      fatos: [],
    },
  ];

  it("formatos 1 a 7 usam a marca FreeMobi e passam na conformidade", () => {
    let ok = 0;
    for (let i = 0; i < 40; i++) {
      const r = comporMensagem({
        lead: { mei: true, razaoSocial: "MARIA SOUZA 1", cnae: "5611201" },
        agora: AGORA_F8,
        seed: `m:${i}`,
        pecas: PECAS_1_7,
        chip: null,
        marca: "freemobi",
      });
      if (!r.ok) continue;
      ok++;
      expect(r.texto).toMatch(/FreeMobi/);
      expect(r.texto).not.toMatch(/MobiMedical/);
    }
    expect(ok).toBeGreaterThan(30);
  });

  it("lead genérico (não MEI) no formato 8: 2 bolhas, Eva, marca e SAIR, sem gancho", () => {
    for (let i = 0; i < 40; i++) {
      const r = comporMensagem({
        lead: { mei: false, generico: true, cnae: "5611201", cidade: "Curitiba" },
        agora: AGORA_F8,
        seed: `g:${i}`,
        pecas: [...SAUDACOES.map((p) => ({ ...p, segmento: "b2b_generico" })), ...GANCHOS],
        chip: null,
        config: { formatosPermitidos: [FORMATO_SAUDACAO_EVA] },
      });
      expect(r.ok).toBe(true);
      if (!r.ok) continue;
      expect(r.bolhas).toHaveLength(2);
      expect(r.bolhas[1]).toMatch(/Eva.*MobiMedical.*SAIR/);
      expect(r.pecaIds.every((id) => id.startsWith("s"))).toBe(true);
    }
  });

  it("lugar vem só da cidade, nunca do bairro", () => {
    const peca: Peca = {
      segmento: "mei_generico",
      etapa: "abertura",
      id: "l",
      parte: "gancho",
      texto: "Estou falando com negócios {bairro_ou_cidade}.",
      fatos: ["lugar"],
    };
    const r = comporMensagem({
      lead: { mei: true, razaoSocial: "MARIA SOUZA 1", bairro: "Batel", cidade: "Curitiba" },
      agora: AGORA_F8,
      seed: "l:1",
      pecas: [...SAUDACOES, peca],
      chip: null,
      config: { formatosPermitidos: [FORMATO_SAUDACAO_EVA] },
    });
    expect(r.ok).toBe(true);
    if (r.ok) expect(r.texto).not.toMatch(/Batel/);
  });
});
