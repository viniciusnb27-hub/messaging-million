import { describe, expect, it } from "vitest";
import {
  comporMensagem,
  segmentoDoLead,
  VARIAVEIS,
  verificarConformidade,
  type Peca,
} from "../../supabase/functions/_shared/mensagensVariadas.ts";
import {
  idDaPeca,
  leadsFicticios,
  LEADS_FICTICIOS,
  PECAS_INICIAIS,
  SEGMENTOS_INICIAIS,
} from "../../supabase/functions/_shared/mensagensVariadasBiblioteca.ts";

const GENERICOS = ["mei_generico", "b2b_generico"];
const PILOTO = ["mei_beleza", "mei_vendedor", "mei_entregador", "mei_restaurantes"];

// Gírias regionais proibidas (o tom é neutro e cordial).
const RE_GIRIA =
  /(?<![\p{L}])(bah|piá|pia|guri|guria|gurizada|gurias|guris|tchê|tche|tri|mano|véi|barbaridade|bagual|uai|oxe)(?![\p{L}])/iu;
const RE_LINK_PRECO_GRATIS =
  /(https?:|www\.|\.com|\.br|bit\.ly|wa\.me|r\s?\$|\d|pre[cç]o|gr[aá]tis|gratuit)/i;

// Id estável: a posição dentro do grupo (segmento.etapa.parte).
const contadores = new Map<string, number>();
const PECAS: Peca[] = PECAS_INICIAIS.map((seed) => {
  const grupo = `${seed.segmento}.${seed.etapa}.${seed.parte}`;
  const indice = contadores.get(grupo) ?? 0;
  contadores.set(grupo, indice + 1);
  return { ...seed, id: idDaPeca(seed, indice) };
});

const grupo = (segmento: string, etapa: string, parte: string) =>
  PECAS.filter((p) => p.segmento === segmento && p.etapa === etapa && p.parte === parte);

/** Tamanho aproximado: variáveis trocadas pelo exemplo mais longo (nome fixo em 5 letras). */
function tamanhoComExemplos(texto: string): number {
  const exemplos: Record<string, string> = Object.fromEntries(
    VARIAVEIS.map((v) => [v.chave, v.exemplo]),
  );
  exemplos.negocio = "seu trabalho com transporte";
  exemplos.primeiro_nome = "Marina";
  const expandido = texto
    .replace(/\[([^\]]*)\]/g, (_, g: string) => g.split("|").sort((a, b) => b.length - a.length)[0])
    .replace(/\{(\w+)\}/g, (_, k: string) => exemplos[k] ?? "");
  return expandido.length;
}

describe("biblioteca inicial de mensagens variadas", () => {
  it("define os segmentos do contrato na ordem certa, dentro de 8h-20h", () => {
    const mei = SEGMENTOS_INICIAIS.filter((s) => s.audiencia === "mei").map((s) => s.slug);
    expect(mei).toEqual([
      "mei_beleza",
      "mei_vendedor",
      "mei_entregador",
      "mei_restaurantes",
      "mei_vestuario",
      "mei_ensino",
      "mei_obras",
      "mei_generico",
    ]);
    expect(SEGMENTOS_INICIAIS.filter((s) => s.audiencia === "b2b")).toHaveLength(6);
    expect(SEGMENTOS_INICIAIS.slice(0, 8).map((s) => s.ordem)).toEqual([
      10, 20, 30, 40, 50, 60, 70, 80,
    ]);
    for (const seg of SEGMENTOS_INICIAIS) {
      expect(seg.horarios.length).toBeGreaterThan(0);
      for (const h of seg.horarios) {
        expect(h.inicio >= "08:00" && h.fim <= "20:00" && h.inicio < h.fim).toBe(true);
      }
    }
  });

  it("tem 8 a 12 versões por segmento, etapa e parte", () => {
    const erros: string[] = [];
    for (const seg of SEGMENTOS_INICIAIS) {
      const generico = GENERICOS.includes(seg.slug);
      const esperado: Array<[string, string]> = [
        ["abertura", "gancho"],
        ["abertura", "pergunta"],
        ["pos_resposta", "beneficio"],
        ["pos_resposta", "pergunta"],
      ];
      if (generico) esperado.push(["abertura", "saudacao"]);
      for (const [etapa, parte] of esperado) {
        const n = grupo(seg.slug, etapa, parte).length;
        // Os ganchos do genérico somam todos os fatos (lugar, tempo, aniversário...): só o mínimo vale.
        const max = generico && parte === "gancho" ? 99 : 12;
        if (n < 8 || n > max) erros.push(`${seg.slug}.${etapa}.${parte}=${n}`);
      }
      // Saudação só existe nos genéricos.
      if (!generico) expect(grupo(seg.slug, "abertura", "saudacao")).toHaveLength(0);
      // Não há peça fora do esperado.
      expect(
        PECAS.filter(
          (p) => p.segmento === seg.slug && p.parte === "beneficio" && p.etapa === "abertura",
        ),
      ).toHaveLength(0);
    }
    expect(erros).toEqual([]);
  });

  it("os ganchos genéricos cobrem cada fato com 5 a 6 versões", () => {
    for (const slug of GENERICOS) {
      const g = grupo(slug, "abertura", "gancho");
      const cont = (f: (p: Peca) => boolean) => g.filter(f).length;
      expect(cont((p) => p.fatos.includes("aniversario"))).toBeGreaterThanOrEqual(5);
      expect(cont((p) => p.fatos.includes("novo"))).toBeGreaterThanOrEqual(5);
      expect(cont((p) => p.fatos.includes("tempo"))).toBeGreaterThanOrEqual(5);
      expect(cont((p) => p.fatos.includes("fantasia"))).toBeGreaterThanOrEqual(5);
      expect(cont((p) => p.fatos.length === 1 && p.fatos[0] === "lugar")).toBeGreaterThanOrEqual(5);
      expect(cont((p) => p.fatos.length === 0)).toBeGreaterThanOrEqual(5);
      for (const p of g.filter((x) => x.fatos.includes("aniversario")))
        expect(p.texto).toMatch(/faz \{anos_empresa\} este mês/);
      for (const p of g.filter((x) => x.fatos.includes("novo")))
        expect(p.texto).toMatch(/abr(iu|ir)/i);
    }
  });

  it("ids são únicos e textos não se repetem dentro do grupo", () => {
    expect(new Set(PECAS.map((p) => p.id)).size).toBe(PECAS.length);
    const vistos = new Set<string>();
    for (const p of PECAS) {
      const chave = `${p.segmento}|${p.etapa}|${p.parte}|${p.texto}`;
      expect(vistos.has(chave), chave).toBe(false);
      vistos.add(chave);
    }
  });

  it("respeita o formato de cada parte da abertura", () => {
    for (const p of PECAS.filter((x) => x.etapa === "abertura")) {
      const t = p.texto;
      if (p.parte === "gancho") {
        expect(t, t).not.toMatch(/\?/);
        expect(tamanhoComExemplos(t), t).toBeLessThanOrEqual(100);
      } else if (p.parte === "pergunta") {
        expect(t.trim().endsWith("?"), t).toBe(true);
        expect((t.match(/\?/g) ?? []).length, t).toBe(1);
        expect(tamanhoComExemplos(t), t).toBeLessThanOrEqual(80);
      } else if (p.parte === "saudacao") {
        expect(tamanhoComExemplos(t), t).toBeLessThanOrEqual(42);
        if (p.texto.includes("{primeiro_nome}")) expect(t).toMatch(/\{primeiro_nome\}/);
      }
    }
    // {primeiro_nome} só nas saudações; "tudo bem?" em no máximo 3 de cada pool.
    expect(
      PECAS.filter((p) => p.parte !== "saudacao" && p.texto.includes("{primeiro_nome}")),
    ).toHaveLength(0);
    for (const slug of GENERICOS) {
      const comPergunta = grupo(slug, "abertura", "saudacao").filter((p) => p.texto.includes("?"));
      expect(comPergunta.length).toBeLessThanOrEqual(3);
    }
    // Sem "seu {negocio}" nem "em {bairro_ou_cidade}" (as variáveis já trazem artigo e preposição).
    for (const p of PECAS) {
      expect(p.texto, p.texto).not.toMatch(
        /\b(seu|sua) \{negocio\}|\b(em|no|na) \{bairro_ou_cidade\}/i,
      );
    }
  });

  it("as peças de abertura não identificam, não pedem SAIR e não vendem", () => {
    for (const p of PECAS.filter((x) => x.etapa === "abertura")) {
      expect(p.texto, p.texto).not.toMatch(/\b(eva|mobimedical|sair)\b/i);
      expect(p.texto, p.texto).not.toMatch(RE_LINK_PRECO_GRATIS);
      expect(p.texto, p.texto).not.toMatch(/\bNR-?1\b/i);
      expect(p.texto, p.texto).not.toMatch(/(promo|desconto|oferta|garant|prezado)/i);
    }
  });

  it("as pós-resposta não têm preço, link, 'grátis' nem promessa", () => {
    for (const p of PECAS.filter((x) => x.etapa === "pos_resposta")) {
      expect(p.texto, p.texto).not.toMatch(
        /(https?:|www\.|\.com|r\s?\$|pre[cç]o|gr[aá]tis|gratuit|garant|cura|100\s?%)/i,
      );
    }
  });

  it("B2B nunca fala de família ou dependentes e MEI nunca fala de colaboradores ou NR-1", () => {
    for (const p of PECAS) {
      if (p.segmento.startsWith("b2b_")) {
        expect(p.texto, p.texto).not.toMatch(/(fam[ií]lia|dependente)/i);
        expect(p.texto, p.texto).not.toMatch(/\bcasa\b.*\bfam/i);
      } else {
        expect(p.texto, p.texto).not.toMatch(/(colaborador|funcion[aá]rio|\bnr-?1\b)/i);
      }
    }
    // NR-1 só nos benefícios (e nas perguntas pós-resposta), nunca na abertura.
    for (const p of PECAS.filter((x) => /nr-?1/i.test(x.texto))) {
      expect(p.etapa).toBe("pos_resposta");
      expect(p.segmento.startsWith("b2b_")).toBe(true);
    }
  });

  it("nenhuma peça tem gíria regional", () => {
    for (const p of PECAS) expect(p.texto, p.texto).not.toMatch(RE_GIRIA);
  });

  it("os fatos de cada peça batem com as variáveis do texto", () => {
    for (const p of PECAS) {
      if (/{(atividade|negocio)}/.test(p.texto)) expect(p.fatos, p.texto).toContain("atividade");
      if (/{bairro_ou_cidade}/.test(p.texto)) expect(p.fatos, p.texto).toContain("lugar");
      if (/{fantasia}/.test(p.texto)) expect(p.fatos, p.texto).toContain("fantasia");
      if (/{anos_empresa}/.test(p.texto)) {
        expect(p.fatos.includes("tempo") || p.fatos.includes("aniversario"), p.texto).toBe(true);
      }
      expect(p.produto).toBe("mobimedical");
    }
  });
});

describe("leads fictícios", () => {
  const leads = leadsFicticios(new Date("2026-10-27T15:00:00Z"));
  const porSegmento = new Map<string, typeof leads>();
  for (const lead of leads) {
    const slug = segmentoDoLead(lead, SEGMENTOS_INICIAIS);
    porSegmento.set(slug, [...(porSegmento.get(slug) ?? []), lead]);
  }

  it("cobrem todos os segmentos (6 no piloto, 2 nos demais)", () => {
    for (const seg of SEGMENTOS_INICIAIS) {
      const n = porSegmento.get(seg.slug)?.length ?? 0;
      expect(n, seg.slug).toBeGreaterThanOrEqual(PILOTO.includes(seg.slug) ? 6 : 2);
    }
    expect(LEADS_FICTICIOS.length).toBe(leads.length);
  });

  it("variam em nome, bairro, aniversário e empresa nova, sem dado real", () => {
    expect(
      leads.some(
        (l) =>
          l.mei &&
          /^[A-Z]{4,}\s[A-Z]{4,}\s\d{11}$/.test(l.razaoSocial ?? "") &&
          !/[AEIOU]/.test(l.razaoSocial ?? ""),
      ),
    ).toBe(true);
    expect(leads.some((l) => !l.bairro)).toBe(true);
    expect(leads.some((l) => l.bairro)).toBe(true);
    expect(
      leads.some((l) => l.dataAbertura?.slice(5, 7) === "10" && !l.dataAbertura.startsWith("2026")),
    ).toBe(true);
    expect(leads.some((l) => l.dataAbertura?.startsWith("2026"))).toBe(true);
    expect(leads.some((l) => !l.dataAbertura)).toBe(true);
    for (const l of leads.filter((x) => x.mei)) {
      expect(l.razaoSocial ?? "").toMatch(/\d{11}$/);
    }
  });
});

describe("composição com a biblioteca inicial", () => {
  const agoras = [
    new Date("2026-10-26T15:00:00Z"), // segunda
    new Date("2026-10-27T13:00:00Z"), // terça
    new Date("2026-10-30T19:00:00Z"), // sexta
  ];
  const leads = leadsFicticios(agoras[1]);

  for (const seg of SEGMENTOS_INICIAIS) {
    it(`compõe 30+ mensagens conformes para ${seg.slug}`, () => {
      const doSegmento = leads.filter((l) => segmentoDoLead(l, SEGMENTOS_INICIAIS) === seg.slug);
      expect(doSegmento.length).toBeGreaterThan(0);
      let ok = 0;
      const textos = new Set<string>();
      for (let i = 0; i < 40; i++) {
        const lead = doSegmento[i % doSegmento.length];
        const agora = agoras[i % agoras.length];
        const r = comporMensagem({
          lead,
          agora,
          seed: `${seg.slug}:${i}`,
          etapa: "abertura",
          pecas: PECAS,
          segmentos: SEGMENTOS_INICIAIS,
        });
        expect(r.ok, `${seg.slug} #${i}: ${JSON.stringify(r)}`).toBe(true);
        if (!r.ok) continue;
        expect(r.segmento).toBe(seg.slug);
        const conf = verificarConformidade(r.texto, { etapa: "abertura", mei: lead.mei });
        expect(conf.problemas, r.texto).toEqual([]);
        expect(r.texto).not.toMatch(RE_GIRIA);
        expect(r.texto).not.toMatch(/\{|\}|§|Prezado/);
        textos.add(r.texto);
        ok++;
      }
      expect(ok).toBeGreaterThanOrEqual(30);
      expect(textos.size).toBeGreaterThanOrEqual(25);

      // Pós-resposta: benefício + pergunta, também conforme.
      for (let i = 0; i < 10; i++) {
        const lead = doSegmento[i % doSegmento.length];
        const r = comporMensagem({
          lead,
          agora: agoras[i % agoras.length],
          seed: `${seg.slug}:pos:${i}`,
          etapa: "pos_resposta",
          pecas: PECAS,
          segmentos: SEGMENTOS_INICIAIS,
        });
        expect(r.ok, `${seg.slug} pos #${i}`).toBe(true);
        if (!r.ok) continue;
        const conf = verificarConformidade(r.texto, { etapa: "pos_resposta", mei: lead.mei });
        expect(conf.problemas, r.texto).toEqual([]);
        expect(r.texto).not.toMatch(RE_GIRIA);
      }
    });
  }
});
