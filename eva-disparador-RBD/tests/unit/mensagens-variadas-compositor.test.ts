import { describe, expect, it } from "vitest";
import {
  comporMensagem,
  reproduzirMensagem,
  seedDoLead,
  verificarConformidade,
  type LeadInput,
  type Peca,
} from "../../supabase/functions/_shared/mensagensVariadas.ts";

const AGORA = new Date("2026-10-27T15:00:00.000Z");
const LEAD: LeadInput = {
  mei: true,
  razaoSocial: "MARIA SILVA 12345678901",
  cnae: "9602501",
  bairro: "Batel",
  cidade: "Curitiba",
};

const PECAS: Peca[] = [
  {
    id: "s1",
    segmento: "mei_beleza",
    etapa: "abertura",
    parte: "saudacao",
    texto: "Oi, {primeiro_nome}!",
    fatos: [],
  },
  {
    id: "s2",
    segmento: "mei_beleza",
    etapa: "abertura",
    parte: "saudacao",
    texto: "Olá, {primeiro_nome}!",
    fatos: [],
  },
  {
    id: "s3",
    segmento: "mei_beleza",
    etapa: "abertura",
    parte: "saudacao",
    texto: "Oi {primeiro_nome}, tudo certo?",
    fatos: [],
  },
  {
    id: "g1",
    segmento: "mei_beleza",
    etapa: "abertura",
    parte: "gancho",
    texto: "Vi que você trabalha com {atividade}.",
    fatos: ["atividade"],
  },
  {
    id: "g2",
    segmento: "mei_beleza",
    etapa: "abertura",
    parte: "gancho",
    texto: "Notei sua atuação em {atividade}.",
    fatos: ["atividade"],
  },
  {
    id: "g3",
    segmento: "mei_beleza",
    etapa: "abertura",
    parte: "gancho",
    texto: "Vi seu trabalho com {atividade}.",
    fatos: ["atividade"],
  },
  {
    id: "p1",
    segmento: "mei_beleza",
    etapa: "abertura",
    parte: "pergunta",
    texto: "Você ainda atende por aí?",
    fatos: [],
  },
  {
    id: "p2",
    segmento: "mei_beleza",
    etapa: "abertura",
    parte: "pergunta",
    texto: "Seu espaço continua aberto?",
    fatos: [],
  },
  {
    id: "p3",
    segmento: "mei_beleza",
    etapa: "abertura",
    parte: "pergunta",
    texto: "Você segue trabalhando nessa área?",
    fatos: [],
  },
];

function compor(seed: string, lead: LeadInput = LEAD, pecas = PECAS) {
  return comporMensagem({
    lead,
    agora: AGORA,
    seed,
    pecas,
    segmentos: [
      {
        slug: "mei_beleza",
        nome: "Beleza e estética",
        audiencia: "mei",
        cnaes: ["9602"],
        ordem: 10,
        horarios: [{ inicio: "08:00", fim: "20:00" }],
      },
    ],
    chip: null,
  });
}

describe("compositor de mensagens variadas", () => {
  it("separa follow-ups de 24h e 72h e registra o intervalo usado", () => {
    const followups = PECAS.map((peca) => ({
      ...peca,
      id: `${peca.id}-24`,
      etapa: "followup" as const,
      followupAposHoras: 24 as const,
    })).concat(
      PECAS.map((peca) => ({
        ...peca,
        id: `${peca.id}-72`,
        etapa: "followup" as const,
        followupAposHoras: 72 as const,
      })),
    );

    const vinteQuatro = comporMensagem({
      lead: LEAD,
      agora: AGORA,
      seed: "followup:24",
      etapa: "followup",
      followupAposHoras: 24,
      pecas: followups,
      segmentos: [
        {
          slug: "mei_beleza",
          nome: "Beleza e estética",
          audiencia: "mei",
          cnaes: ["9602"],
          ordem: 10,
          horarios: [{ inicio: "08:00", fim: "20:00" }],
        },
      ],
    });
    const setentaEDuas = comporMensagem({
      lead: LEAD,
      agora: AGORA,
      seed: "followup:72",
      etapa: "followup",
      followupAposHoras: 72,
      pecas: followups,
      segmentos: [
        {
          slug: "mei_beleza",
          nome: "Beleza e estética",
          audiencia: "mei",
          cnaes: ["9602"],
          ordem: 10,
          horarios: [{ inicio: "08:00", fim: "20:00" }],
        },
      ],
    });

    expect(vinteQuatro.ok).toBe(true);
    expect(setentaEDuas.ok).toBe(true);
    if (vinteQuatro.ok && setentaEDuas.ok) {
      expect(vinteQuatro.registro.followupAposHoras).toBe(24);
      expect(setentaEDuas.registro.followupAposHoras).toBe(72);
      expect(vinteQuatro.pecaIds.every((id) => id.endsWith("-24"))).toBe(true);
      expect(setentaEDuas.pecaIds.every((id) => id.endsWith("-72"))).toBe(true);
    }
  });

  it("gera textos distintos para seeds diferentes e repete o mesmo texto para a mesma seed", () => {
    const seed = seedDoLead("campanha-ficticia", "contato-ficticio-1");
    const primeira = compor(seed);
    const segunda = compor(seed);
    expect(primeira.ok).toBe(true);
    expect(segunda).toEqual(primeira);

    const textos = new Set<string>();
    for (let i = 0; i < 40; i++) {
      const resultado = compor(seedDoLead("campanha-ficticia", `contato-ficticio-${i}`));
      expect(resultado.ok, `seed ${i}: ${JSON.stringify(resultado)}`).toBe(true);
      if (resultado.ok) textos.add(resultado.texto);
    }
    expect(textos.size).toBeGreaterThanOrEqual(25);
  });

  it("remove nome estranho sem deixar tratamento genérico ou marcador", () => {
    const resultado = compor("lead-sem-nome", { ...LEAD, razaoSocial: "XQZPT RZZQ 12345678901" });
    expect(resultado.ok).toBe(true);
    if (!resultado.ok) return;
    expect(resultado.nomeUsado).toBe(false);
    expect(resultado.texto).not.toMatch(/XQZPT|RZZQ|prezado|cliente/i);
    expect(resultado.texto).not.toMatch(/[{}§]/);
    expect(resultado.texto).toMatch(/Eva.*MobiMedical/i);
    expect(resultado.texto).toMatch(/SAIR\.?/i);
  });

  it("reproduz exatamente a composição registrada para o mesmo lead e as mesmas peças", () => {
    const resultado = compor("campanha:contato-estavel");
    expect(resultado.ok).toBe(true);
    if (!resultado.ok) return;
    expect(
      reproduzirMensagem(resultado.registro, LEAD, PECAS, [
        {
          slug: "mei_beleza",
          nome: "Beleza e estética",
          audiencia: "mei",
          cnaes: ["9602"],
          ordem: 10,
          horarios: [{ inicio: "08:00", fim: "20:00" }],
        },
      ]),
    ).toEqual({ texto: resultado.texto, bolhas: resultado.bolhas });
  });

  it("barra mensagens fora da conformidade e deixa claro o motivo", () => {
    expect(verificarConformidade("", { etapa: "abertura" }).problemas).toContain("vazio");
    expect(
      verificarConformidade(
        "Oi! https://exemplo.invalid Eva da MobiMedical. Responda SAIR. Você segue?",
        { etapa: "abertura" },
      ).problemas,
    ).toContain("link");
    expect(
      verificarConformidade("Oi! Eva da MobiMedical. Responda SAIR. Você segue?", {
        etapa: "abertura",
        maxChars: 10,
      }).problemas,
    ).toContain("longo");

    const pecasComLink = PECAS.filter((peca) => peca.parte !== "gancho").concat({
      id: "g1",
      segmento: "mei_beleza",
      etapa: "abertura",
      parte: "gancho",
      texto: "Vi que você trabalha com {atividade}. Veja https://exemplo.invalid",
      fatos: ["atividade"],
    });
    const resultado = compor("conformidade", LEAD, pecasComLink);
    expect(resultado).toEqual(expect.objectContaining({ ok: false, motivo: "nao_conforme" }));
  });

  it("trava a composição quando a assinatura está no histórico recente do chip", () => {
    const anterior = compor("mesma-seed");
    expect(anterior.ok).toBe(true);
    if (!anterior.ok) return;

    const repetida = comporMensagem({
      lead: LEAD,
      agora: AGORA,
      seed: "mesma-seed",
      pecas: PECAS,
      segmentos: [
        {
          slug: "mei_beleza",
          nome: "Beleza e estética",
          audiencia: "mei",
          cnaes: ["9602"],
          ordem: 10,
          horarios: [{ inicio: "08:00", fim: "20:00" }],
        },
      ],
      chip: { id: "chip-ficticio" },
      estado: { recentesChip: [{ simhash: anterior.simhash, formato: anterior.formato }] },
      config: { distanciaMinChip: 64, distanciaMinGeral: 64, tentativas: 3 },
    });
    expect(repetida).toEqual(expect.objectContaining({ ok: false, motivo: "muito_parecida" }));
  });
});
