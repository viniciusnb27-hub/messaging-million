import { describe, expect, it } from "vitest";
import {
  contarPecas,
  explicarErro,
  fatosDaPeca,
  formatarDataHora,
  gerarAmostra,
  inserirVariavel,
  lerArvore,
  lerCnaes,
  leadsFicticios,
  moverItem,
  partesDaEtapa,
  pecasVencedoras,
  renderizarPeca,
  rotuloAutor,
  selosDaPeca,
  slugDoSegmento,
  validarHorarios,
  validarPeca,
  validarSegmento,
  type PecaRow,
  type SegmentoRow,
} from "@/lib/eva/campaigns/message-library";

import {
  nomeSoLetras,
  verificarConformidade,
} from "../../supabase/functions/_shared/mensagensVariadas";

const AGORA = new Date("2026-10-27T15:00:00.000Z");

function peca(sobrescrever: Partial<PecaRow> & { id: string }): PecaRow {
  return {
    segmento: "mei_beleza",
    etapa: "abertura",
    parte: "gancho",
    followupAposHoras: null,
    texto: "texto de teste",
    fatos: [],
    status: "aprovada",
    origem: "editor",
    versao: 1,
    motivoPausa: null,
    atualizadoEm: null,
    enviados: 0,
    respostas: 0,
    vendas: 0,
    sair: 0,
    bloqueios: 0,
    peso: 1,
    ...sobrescrever,
  };
}

describe("lerArvore", () => {
  it("lê o que o banco devolve e ignora lixo", () => {
    const arvore = lerArvore({
      podeEditar: true,
      ligado: false,
      segmentos: [
        {
          slug: "b",
          nome: "B",
          audiencia: "b2b",
          cnaes: ["47"],
          ordem: 20,
          horarios: [],
          ativo: true,
        },
        {
          slug: "a",
          nome: "A",
          audiencia: "mei",
          cnaes: [],
          ordem: 10,
          horarios: [{ inicio: "09:00", fim: "11:00" }],
        },
        { nome: "sem slug" },
      ],
      pecas: [
        {
          id: "p1",
          segmento: "a",
          etapa: "abertura",
          parte: "gancho",
          texto: "Oi",
          fatos: ["lugar", "xxx"],
          status: "aprovada",
          enviados: "10",
          peso: "1.5",
        },
        { id: "p2", etapa: "inexistente", parte: "gancho", status: "aprovada" },
      ],
      config: {
        aprendizado_ativo: true,
        teto_pct: "0.05",
        amostra_minima: 300,
        limiar_sair_pct: 2,
        limiar_bloqueio_pct: 1,
      },
    });
    expect(arvore.podeEditar).toBe(true);
    expect(arvore.ligado).toBe(false);
    expect(arvore.segmentos.map((s) => s.slug)).toEqual(["a", "b"]);
    expect(arvore.segmentos[0].horarios).toEqual([{ inicio: "09:00", fim: "11:00" }]);
    expect(arvore.pecas).toHaveLength(1);
    expect(arvore.pecas[0].fatos).toEqual(["lugar"]);
    expect(arvore.pecas[0].enviados).toBe(10);
    expect(arvore.pecas[0].peso).toBe(1.5);
    expect(arvore.config).toEqual({
      aprendizadoAtivo: true,
      tetoPct: 0.05,
      amostraMinima: 300,
      limiarSairPct: 2,
      limiarBloqueioPct: 1,
    });
  });

  it("aguenta resposta vazia sem quebrar", () => {
    const arvore = lerArvore(null);
    expect(arvore).toEqual({
      podeEditar: false,
      ligado: false,
      segmentos: [],
      pecas: [],
      config: null,
    });
  });
});

describe("contagens, partes e selos", () => {
  it("conta por nó e separa as aguardando aprovação, sem contar arquivadas", () => {
    const pecas = [
      peca({ id: "1" }),
      peca({ id: "2", status: "aguardando_aprovacao" }),
      peca({ id: "3", etapa: "followup" }),
      peca({ id: "4", status: "arquivada" }),
      peca({ id: "5", segmento: "outro" }),
    ];
    expect(contarPecas(pecas)).toEqual({ total: 4, aguardando: 1 });
    expect(contarPecas(pecas, { segmento: "mei_beleza", etapa: "abertura" })).toEqual({
      total: 2,
      aguardando: 1,
    });
    expect(
      contarPecas(pecas, { segmento: "mei_beleza", etapa: "abertura", parte: "pergunta" }),
    ).toEqual({ total: 0, aguardando: 0 });
  });

  it("mostra as partes que cada etapa usa e qualquer parte que já tenha peça", () => {
    expect(partesDaEtapa("pos_resposta")).toEqual(["beneficio", "pergunta"]);
    expect(partesDaEtapa("abertura")).toEqual(["saudacao", "gancho", "pergunta"]);
    expect(partesDaEtapa("abertura", [peca({ id: "1", parte: "beneficio" })])).toEqual([
      "saudacao",
      "gancho",
      "beneficio",
      "pergunta",
    ]);
  });

  it("usa os selos em português", () => {
    expect(selosDaPeca(peca({ id: "1" }), false).map((s) => s.texto)).toEqual(["Ativa"]);
    expect(selosDaPeca(peca({ id: "1", status: "aguardando_aprovacao" }), false)[0].texto).toBe(
      "Aguardando aprovação",
    );
    expect(selosDaPeca(peca({ id: "1", status: "pausada" }), false)[0].texto).toBe("Pausada");
    expect(selosDaPeca(peca({ id: "1", status: "pausada_auto" }), false)[0].texto).toBe(
      "Pausada sozinha",
    );
    expect(selosDaPeca(peca({ id: "1", status: "reprovada" }), false)[0].texto).toBe("Reprovada");
    expect(selosDaPeca(peca({ id: "1" }), true).map((s) => s.texto)).toEqual([
      "Ativa",
      "Vencedora",
    ]);
  });
});

describe("pecasVencedoras", () => {
  const base = { enviados: 300, sair: 3, bloqueios: 1 };
  it("coroa a maior taxa de resposta com amostra e sem SAIR acima do limite", () => {
    const pecas = [
      peca({ id: "a", ...base, respostas: 30 }),
      peca({ id: "b", ...base, respostas: 60 }),
      peca({ id: "c", enviados: 50, respostas: 40 }), // amostra pequena: fora
      peca({ id: "d", ...base, respostas: 90, sair: 30 }), // SAIR alto: fora
    ];
    expect([...pecasVencedoras(pecas)]).toEqual(["b"]);
  });

  it("não coroa quando só há uma versão comparável, em empate ou sem resposta", () => {
    expect(pecasVencedoras([peca({ id: "a", ...base, respostas: 30 })]).size).toBe(0);
    expect(
      pecasVencedoras([
        peca({ id: "a", ...base, respostas: 30 }),
        peca({ id: "b", ...base, respostas: 30 }),
      ]).size,
    ).toBe(0);
    expect(
      pecasVencedoras([
        peca({ id: "a", ...base, respostas: 0 }),
        peca({ id: "b", ...base, respostas: 0 }),
      ]).size,
    ).toBe(0);
  });

  it("usa a amostra mínima da configuração e compara só dentro da mesma parte", () => {
    const pecas = [
      peca({ id: "a", enviados: 100, respostas: 10 }),
      peca({ id: "b", enviados: 100, respostas: 20 }),
      peca({ id: "c", parte: "pergunta", enviados: 100, respostas: 50 }),
    ];
    expect(pecasVencedoras(pecas).size).toBe(0);
    expect([...pecasVencedoras(pecas, { amostraMinima: 100 })]).toEqual(["b"]);
  });

  it("ignora versões pausadas", () => {
    const pecas = [
      peca({ id: "a", ...base, respostas: 30 }),
      peca({ id: "b", ...base, respostas: 60, status: "pausada" }),
    ];
    expect(pecasVencedoras(pecas).size).toBe(0);
  });
});

describe("editor: variáveis, fatos e prévia", () => {
  it("insere a variável na posição do cursor sem digitar chaves", () => {
    expect(inserirVariavel("Oi, !", 4, 4, "primeiro_nome")).toEqual({
      texto: "Oi, {primeiro_nome}!",
      cursor: 19,
    });
    expect(inserirVariavel("Oi XXX", 3, 6, "fantasia").texto).toBe("Oi {fantasia}");
  });

  it("soma aniversário e empresa nova aos fatos que as variáveis exigem", () => {
    expect(fatosDaPeca("Vi {bairro_ou_cidade}", { aniversario: true }).sort()).toEqual([
      "aniversario",
      "lugar",
    ]);
    expect(fatosDaPeca("{atividade} e {fantasia}", { novo: true }).sort()).toEqual([
      "atividade",
      "fantasia",
      "novo",
    ]);
  });

  it("tem cinco contatos fictícios, em Curitiba e Porto Alegre e região, um sem nome confiável", () => {
    const leads = leadsFicticios(AGORA);
    expect(leads).toHaveLength(5);
    const cidades = leads.map((item) => item.lead.cidade);
    expect(cidades).toContain("Curitiba");
    expect(cidades).toContain("Porto Alegre");
    expect(cidades).toContain("Canoas");
    expect(cidades).toContain("São José dos Pinhais");
    const semNome = renderizarPeca("Oi, {primeiro_nome}!", [], leads[2], AGORA);
    expect(semNome.texto).toBe("Oi!");
    const comNome = renderizarPeca("Oi, {primeiro_nome}!", [], leads[0], AGORA);
    expect(comNome.texto).toBe("Oi, Maria!");
  });

  it("troca as variáveis pelos dados do contato fictício", () => {
    const [primeiro] = leadsFicticios(AGORA);
    const previa = renderizarPeca(
      "Vi que {negocio} fica {bairro_ou_cidade}. {fantasia}, {anos_empresa}.",
      ["atividade", "lugar", "fantasia", "tempo"],
      primeiro,
      AGORA,
    );
    expect(previa.texto).toBe("Vi que seu salão fica em Curitiba. Studio Bela Forma, 3 anos.");
    expect(previa.texto).not.toMatch(/[{}]/);
    expect(previa.usaria).toBe(true);
  });

  it("avisa quando a versão não serviria para o contato", () => {
    const leads = leadsFicticios(AGORA);
    const previa = renderizarPeca("Parabéns pelo aniversário", ["aniversario"], leads[1], AGORA);
    expect(previa.usaria).toBe(false);
    expect(previa.faltando).toEqual(["mês de aniversário do CNPJ"]);
    expect(renderizarPeca("Parabéns", ["aniversario"], leads[0], AGORA).usaria).toBe(true);
    expect(renderizarPeca("Que bom", ["novo"], leads[1], AGORA).usaria).toBe(true);
  });
});

describe("validarPeca", () => {
  const entrada = { etapa: "abertura" as const, parte: "gancho" as const, outras: [] };

  it("aceita um gancho comum", () => {
    const resultado = validarPeca({
      ...entrada,
      texto: "Vi que {negocio} fica {bairro_ou_cidade}",
    });
    expect(resultado.erros).toEqual([]);
    expect(resultado.ok).toBe(true);
    expect(resultado.fatos.sort()).toEqual(["atividade", "lugar"]);
  });

  it("não exige a identificação, o SAIR nem a pergunta (o código coloca)", () => {
    expect(validarPeca({ ...entrada, texto: "Passei pra dar um oi" }).ok).toBe(true);
  });

  it("barra link, preço, grátis e promessa na 1ª mensagem", () => {
    expect(validarPeca({ ...entrada, texto: "Veja em www.exemplo.com" }).erros).toContain(
      "Não pode ter link.",
    );
    expect(validarPeca({ ...entrada, texto: "Sai por R$ 49 no mês" }).erros).toContain(
      "Não pode ter preço nem forma de pagamento.",
    );
    expect(validarPeca({ ...entrada, texto: "Teste grátis hoje" }).erros.join(" ")).toContain(
      "grátis",
    );
    expect(validarPeca({ ...entrada, texto: "Lucro garantido" }).ok).toBe(false);
  });

  it("na pós-resposta só barra promessa, não o grátis comum", () => {
    const pos = { etapa: "pos_resposta" as const, parte: "beneficio" as const, outras: [] };
    expect(validarPeca({ ...pos, texto: "Dá para conhecer sem custo" }).ok).toBe(true);
    expect(validarPeca({ ...pos, texto: "Renda extra garantida" }).ok).toBe(false);
  });

  it("limita gancho e pergunta a 140 caracteres", () => {
    const longo = `Vi que ${"muito ".repeat(30)}importante`;
    const resultado = validarPeca({ ...entrada, texto: longo });
    expect(resultado.ok).toBe(false);
    expect(resultado.erros[0]).toContain("140 caracteres");
    expect(resultado.limite).toBe(140);
    expect(validarPeca({ ...entrada, parte: "pergunta", texto: longo }).limite).toBe(140);
  });

  it("recusa variável que não existe e texto vazio", () => {
    expect(validarPeca({ ...entrada, texto: "Oi {cor_do_carro}" }).ok).toBe(false);
    expect(validarPeca({ ...entrada, texto: "  " }).ok).toBe(false);
  });

  it("recusa aniversário e empresa nova ao mesmo tempo", () => {
    const resultado = validarPeca({
      ...entrada,
      texto: "Vi que {fantasia} existe",
      extras: { aniversario: true, novo: true },
    });
    expect(resultado.ok).toBe(false);
  });

  it("bloqueia versão parecida demais com outra do mesmo grupo e diz qual", () => {
    const original = "Vi que {negocio} fica {bairro_ou_cidade} e queria falar rapidinho com você";
    const resultado = validarPeca({
      ...entrada,
      texto: "Vi que {negocio} fica {bairro_ou_cidade} e queria falar rapidinho com você.",
      outras: [{ id: "x", texto: original }],
    });
    expect(resultado.parecida?.id).toBe("x");
    expect(resultado.parecida?.distancia).toBeLessThanOrEqual(6);
    expect(resultado.ok).toBe(false);
  });

  it("não compara a versão com ela mesma e aceita textos diferentes", () => {
    const original = "Vi que {negocio} fica {bairro_ou_cidade} e queria falar rapidinho com você";
    expect(
      validarPeca({
        ...entrada,
        texto: original,
        idAtual: "x",
        outras: [{ id: "x", texto: original }],
      }).parecida,
    ).toBeNull();
    expect(
      validarPeca({
        ...entrada,
        texto: "Estive olhando o comércio da região e seu nome chamou atenção",
        outras: [{ id: "x", texto: original }],
      }).parecida,
    ).toBeNull();
  });
});

describe("segmentos", () => {
  it("lê CNAEs separados por vírgula e aponta os inválidos", () => {
    expect(lerCnaes("9602-5/01, 9602502 ; 96")).toEqual({
      cnaes: ["9602501", "9602502", "96"],
      invalidos: [],
    });
    expect(lerCnaes("abc, 9, 96025019").invalidos).toEqual(["abc", "9", "96025019"]);
    expect(lerCnaes("9602, 9602").cnaes).toEqual(["9602"]);
  });

  it("valida horários dentro de 08:00 e 20:00", () => {
    expect(
      validarHorarios([
        { inicio: "09:00", fim: "11:00" },
        { inicio: "14:00", fim: "17:00" },
      ]),
    ).toEqual([]);
    expect(validarHorarios([{ inicio: "07:30", fim: "11:00" }])[0]).toContain("08:00 e 20:00");
    expect(validarHorarios([{ inicio: "18:00", fim: "20:30" }])[0]).toContain("08:00 e 20:00");
    expect(validarHorarios([{ inicio: "12:00", fim: "10:00" }])[0]).toContain("depois do começo");
    expect(validarHorarios([{ inicio: "", fim: "10:00" }])[0]).toContain("Preencha");
    expect(
      validarHorarios([
        { inicio: "09:00", fim: "12:00" },
        { inicio: "11:00", fim: "13:00" },
      ]),
    ).toContain("Os horários não podem se sobrepor.");
  });

  it("valida o formulário inteiro", () => {
    expect(validarSegmento({ nome: "Beleza", cnaesTexto: "9602", horarios: [] })).toEqual([]);
    expect(validarSegmento({ nome: "B", cnaesTexto: "x1", horarios: [] })).toHaveLength(2);
  });

  it("gera código do segmento sem acento e sem repetir", () => {
    expect(slugDoSegmento("Salão & Estética", "mei", [])).toBe("mei_salao_estetica");
    expect(slugDoSegmento("Mercados", "b2b", ["b2b_mercados"])).toBe("b2b_mercados_2");
  });

  it("reordena por arrastar ou por botão", () => {
    expect(moverItem(["a", "b", "c"], 0, 2)).toEqual(["b", "c", "a"]);
    expect(moverItem(["a", "b", "c"], 2, 0)).toEqual(["c", "a", "b"]);
    expect(moverItem(["a", "b", "c"], 1, 1)).toEqual(["a", "b", "c"]);
    expect(moverItem(["a", "b"], 0, 9)).toEqual(["b", "a"]);
  });
});

describe("histórico e erros", () => {
  it("mostra Você ou Outra pessoa da equipe, nunca o id", () => {
    expect(rotuloAutor("u1", "u1")).toBe("Você");
    expect(rotuloAutor("u2", "u1")).toBe("Outra pessoa da equipe");
    expect(rotuloAutor("u2", null)).toBe("Outra pessoa da equipe");
    expect(rotuloAutor(null, "u1")).toBe("Sistema");
  });

  it("formata a data como dd/mm/aaaa hh:mm no horário de Brasília", () => {
    expect(formatarDataHora("2026-10-27T15:05:00.000Z")).toBe("27/10/2026 12:05");
    expect(formatarDataHora(null)).toBe("—");
    expect(formatarDataHora("lixo")).toBe("—");
  });

  it("traduz o erro do banco em frase em português", () => {
    expect(explicarErro({ code: "42501", message: "permission denied" })).toContain("Diretoria");
    expect(explicarErro({ code: "P0002", message: "not found" })).toContain("Atualize a tela");
    expect(
      explicarErro({ code: "22023", message: "O horário precisa ficar entre 08:00 e 20:00." }),
    ).toBe("O horário precisa ficar entre 08:00 e 20:00.");
    expect(explicarErro({ code: "22023", message: "invalid input" })).toContain(
      "não foram aceitos",
    );
    expect(explicarErro(new Error("fetch failed"))).toContain("Tente de novo");
    expect(explicarErro(null)).toContain("Tente de novo");
  });
});

describe("amostra montada", () => {
  const segmento: SegmentoRow = {
    slug: "mei_beleza",
    nome: "Beleza",
    audiencia: "mei",
    cnaes: ["9602"],
    ordem: 10,
    horarios: [],
    horarioChuva: null,
    ativo: true,
  };

  it("sem peças ativas devolve 20 itens explicando o que falta", () => {
    const itens = gerarAmostra(segmento, [], AGORA);
    expect(itens).toHaveLength(20);
    expect(itens.every((item) => !item.ok)).toBe(true);
    const primeiro = itens[0];
    expect(primeiro.ok ? "" : primeiro.motivo).toContain("Faltam peças ativas");
  });

  it("monta 20 prévias fictícias com peças aguardando aprovação, sem usar peças pausadas", () => {
    const pecas = [
      peca({
        id: "saudacao-pendente",
        parte: "saudacao",
        texto: "Oi, {primeiro_nome}!",
        status: "aguardando_aprovacao",
      }),
      peca({
        id: "gancho-pendente",
        parte: "gancho",
        texto: "Vi que você trabalha com {atividade}.",
        fatos: ["atividade"],
        status: "aguardando_aprovacao",
      }),
      peca({
        id: "pergunta-pendente",
        parte: "pergunta",
        texto: "Você ainda atende clientes?",
        status: "aguardando_aprovacao",
      }),
      peca({
        id: "gancho-pausado",
        parte: "gancho",
        texto: "Esta peça pausada não deve aparecer.",
        status: "pausada",
      }),
    ];

    const itens = gerarAmostra(segmento, pecas, AGORA);

    expect(itens).toHaveLength(20);
    expect(itens.every((item) => item.ok)).toBe(true);
    for (const item of itens) {
      if (!item.ok) continue;
      const texto = item.bolhas.join(" ");
      expect(texto).toContain("MobiMedical");
      expect(texto).toContain("SAIR");
      expect(texto).not.toContain("Esta peça pausada");
      expect(texto).not.toMatch(/[{}[\]§]/);
    }
  });

  it("monta 20 mensagens com as peças ativas, sem marcador sobrando", () => {
    const pecas = [
      peca({ id: "s1", parte: "saudacao", texto: "Oi, {primeiro_nome}!" }),
      peca({ id: "s2", parte: "saudacao", texto: "[Olá|Oi]! {saudacao_hora}" }),
      peca({
        id: "g1",
        parte: "gancho",
        texto: "Vi que {negocio} fica {bairro_ou_cidade}",
        fatos: ["atividade", "lugar"],
      }),
      peca({ id: "g2", parte: "gancho", texto: "Passei pra dar um oi" }),
      peca({ id: "q1", parte: "pergunta", texto: "Posso te explicar rapidinho?" }),
      peca({ id: "q2", parte: "pergunta", texto: "Faz sentido a gente conversar?" }),
      peca({ id: "x", parte: "gancho", texto: "Esta está pausada", status: "pausada" }),
    ];
    const itens = gerarAmostra(segmento, pecas, AGORA);
    expect(itens).toHaveLength(20);
    const montadas = itens.filter((item) => item.ok);
    expect(montadas.length).toBeGreaterThan(0);
    for (const item of montadas) {
      if (!item.ok) continue;
      const texto = item.bolhas.join(" ");
      expect(texto).toContain("MobiMedical");
      expect(texto).toContain("SAIR");
      expect(texto).not.toMatch(/[{}[\]§]/);
      expect(texto).not.toContain("Esta está pausada");
    }
  });
});

describe("abertura em 2 bolhas: conformidade", () => {
  const ok =
    "Oi, tudo bem?\n\nAqui é a Eva, sou da MobiMedical. Se não quiser receber, responda SAIR.";
  it("aceita abertura sem gancho nem pergunta própria", () => {
    expect(verificarConformidade(ok, { aberturaCurta: true, mei: true }).ok).toBe(true);
    expect(
      verificarConformidade("Oi!\n\nAqui é a Eva, da MobiMedical. Responda SAIR.", {
        aberturaCurta: true,
        mei: true,
      }).ok,
    ).toBe(true);
  });
  it("rejeita qualquer dígito", () => {
    const r = verificarConformidade(ok.replace("Oi", "Oi 2"), { aberturaCurta: true, mei: true });
    expect(r.problemas).toContain("digito_na_abertura");
  });
  it("exige a marca informada", () => {
    expect(
      verificarConformidade(ok, { aberturaCurta: true, marca: "freemobi" }).problemas,
    ).toContain("sem_identificacao_empresa");
  });
  it("nome só com letras", () => {
    expect(nomeSoLetras("Richard")).toBe("Richard");
    expect(nomeSoLetras("RICHARD")).toBe("Richard");
    expect(nomeSoLetras("Richard1")).toBeNull();
    expect(nomeSoLetras("12.345 Richard")).toBeNull();
    expect(nomeSoLetras(null)).toBeNull();
  });
});
