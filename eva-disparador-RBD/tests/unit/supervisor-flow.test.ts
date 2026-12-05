import { describe, expect, it } from "vitest";
import {
  parseSupervisorCorrecao,
  parseSupervisorProblemas,
  parseSupervisorResumo,
  supervisorMaiorSeveridade,
} from "@/lib/eva/supervisor";
import {
  buildResumoPrompt,
  parseResumoItems,
  sanitizeResumo,
  SUPERVISOR_RESUMO_MAX_CHARS,
} from "../../supabase/functions/_shared/supervisor-resumo";

describe("Supervisor do Flow: leitura das RPCs", () => {
  it("lê a lista de problemas e o mapa por lead", () => {
    const lido = parseSupervisorProblemas({
      ligado: true,
      total: 2,
      problemas: [
        {
          id: "p1",
          checagem: "etapa_status",
          titulo: "Etapa do Flow diferente do status do cliente",
          lead_id: "l1",
          severidade: "WARNING",
          problema: "Etapa errada.",
          regra: "O status manda.",
          sugestao: "Mover o lead.",
          autocorrigivel: true,
          detectado_em: "2026-10-28T12:00:00Z",
        },
      ],
      por_lead: { l1: { total: 1, severidade: "WARNING", checagens: ["etapa_status"] } },
    });
    expect(lido.ligado).toBe(true);
    expect(lido.problemas[0]).toMatchObject({
      id: "p1",
      leadId: "l1",
      autocorrigivel: true,
      refId: null,
    });
    expect(lido.porLead.l1).toEqual({
      total: 1,
      severidade: "WARNING",
      checagens: ["etapa_status"],
    });
  });

  it("não quebra com resposta vazia ou torta", () => {
    expect(parseSupervisorProblemas(null)).toEqual({
      ligado: false,
      total: 0,
      problemas: [],
      porLead: {},
    });
    expect(parseSupervisorProblemas({ problemas: "x", por_lead: [] }).problemas).toEqual([]);
    expect(
      parseSupervisorProblemas({ problemas: [{ severidade: "???" }] }).problemas[0].severidade,
    ).toBe("WARNING");
  });

  it("lê o resumo do card Supervisor (mesmas chaves que a aba Agentes usa)", () => {
    const lido = parseSupervisorResumo({
      ligado: true,
      autocorrecao: false,
      checagens_hoje: 44,
      rodadas_hoje: 4,
      problemas_abertos: 9,
      corrigidos: 2,
      corrigidos_automaticos: 1,
      ultima_execucao: "2026-10-28T15:00:00Z",
      por_checagem: [
        { checagem: "duplicado", titulo: "Lead duplicado", abertos: 3, severidade: "WARNING" },
      ],
      limites: { SLA_VENDEDOR: 4 },
      resumo_ia: "Tudo certo.",
    });
    expect(lido).toMatchObject({
      ligado: true,
      autocorrecao: false,
      checagensHoje: 44,
      problemasAbertos: 9,
      corrigidos: 2,
      resumoIa: "Tudo certo.",
    });
    expect(lido.porChecagem[0].abertos).toBe(3);
    expect(lido.limites.SLA_VENDEDOR).toBe(4);
    expect(parseSupervisorResumo(undefined).checagensHoje).toBe(0);
  });

  it("lê o resultado do clique", () => {
    expect(
      parseSupervisorCorrecao({
        ok: true,
        corrigido: true,
        etapa_nova: "CLIENTE_ATIVO",
        mensagem: "Lead movido.",
      }),
    ).toEqual({
      ok: true,
      corrigido: true,
      etapaNova: "CLIENTE_ATIVO",
      motivo: null,
      mensagem: "Lead movido.",
    });
    expect(parseSupervisorCorrecao({ ok: false, motivo: "sem_correcao_segura" }).motivo).toBe(
      "sem_correcao_segura",
    );
  });

  it("escolhe a maior severidade para o selo", () => {
    expect(supervisorMaiorSeveridade([])).toBeNull();
    expect(
      supervisorMaiorSeveridade([
        { severidade: "WARNING" },
        { severidade: "BLOCKING" },
        { severidade: "ERROR" },
      ]),
    ).toBe("BLOCKING");
  });
});

describe("Supervisor do Flow: resumo diário com IA", () => {
  const item = {
    empresa_id: "e1",
    dia: "2026-10-28",
    checagens_hoje: 44,
    problemas_abertos: 9,
    novos_hoje: 3,
    corrigidos_hoje: 2,
    por_checagem: [
      { titulo: "Lead duplicado", abertos: 3, severidade: "WARNING" },
      { titulo: "Sem nada", abertos: 0 },
    ],
  };

  it("lê só itens bem formados e corta o excesso", () => {
    expect(parseResumoItems(null)).toEqual([]);
    expect(parseResumoItems([{ nada: 1 }, "x"])).toEqual([]);
    const lidos = parseResumoItems([item, ...Array.from({ length: 10 }, () => item)]);
    expect(lidos).toHaveLength(5);
    expect(lidos[0].por_checagem).toEqual([
      { titulo: "Lead duplicado", abertos: 3, severidade: "WARNING" },
    ]);
  });

  it("monta o pedido só com números e títulos", () => {
    const prompt = buildResumoPrompt(parseResumoItems([item])[0]);
    expect(prompt).toContain("Problemas abertos agora: 9");
    expect(prompt).toContain("- Lead duplicado: 3");
    expect(prompt).not.toContain("Sem nada");
    expect(buildResumoPrompt({ ...parseResumoItems([item])[0], por_checagem: [] })).toContain(
      "Nenhum problema aberto.",
    );
  });

  it("limpa a resposta: sem e-mail, sem número longo, uma linha, tamanho limitado", () => {
    expect(sanitizeResumo(null)).toBeNull();
    expect(sanitizeResumo("   ")).toBeNull();
    expect(sanitizeResumo("Fale com ana@exemplo.com ou (41) 98888-0008.\n\nTudo certo.")).toBe(
      "Fale com ou . Tudo certo.",
    );
    expect(sanitizeResumo("a".repeat(2000))!.length).toBeLessThanOrEqual(
      SUPERVISOR_RESUMO_MAX_CHARS,
    );
    expect(sanitizeResumo("Hoje houve 9 pontos de atenção.")).toBe(
      "Hoje houve 9 pontos de atenção.",
    );
  });
});
