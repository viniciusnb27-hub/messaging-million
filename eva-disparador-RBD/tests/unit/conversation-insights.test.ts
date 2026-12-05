import { describe, expect, it } from "vitest";
import {
  buildReport,
  buildTranscript,
  costMicroUsd,
  DEFAULT_COST_CAP_MICRO_USD,
  MAX_COST_CAP_MICRO_USD,
  parseEvaluation,
  parseSuggestions,
  resolveCostCap,
  topLossReasons,
  worstCaseCallCost,
  type EvaluatedRow,
} from "../../supabase/functions/_shared/conversation-insights";

const row = (outcome: "won" | "lost", loss_reason: string | null, q = 3): EvaluatedRow => ({
  outcome,
  loss_reason,
  main_objection: null,
  quality_score: q,
  stuck_stage: null,
  summary: null,
});

describe("conversation insights", () => {
  it("calcula custo do gpt-6-luna (padrão) e da reserva em micro-dólares", () => {
    expect(costMicroUsd(1_000_000, 0)).toBe(100_000);
    expect(costMicroUsd(0, 1_000_000)).toBe(500_000);
    expect(costMicroUsd(1_000_000, 0, "gpt-6.1-terra")).toBe(1_000_000);
    expect(costMicroUsd(1_000_000, 0, "modelo-desconhecido")).toBe(10_000_000);
    expect(costMicroUsd(-5, -5)).toBe(0);
  });

  it("limita o teto de custo", () => {
    expect(resolveCostCap(undefined)).toBe(DEFAULT_COST_CAP_MICRO_USD);
    expect(resolveCostCap(-1)).toBe(DEFAULT_COST_CAP_MICRO_USD);
    expect(resolveCostCap(10_000_000)).toBe(MAX_COST_CAP_MICRO_USD);
    expect(resolveCostCap(1234)).toBe(1234);
  });

  it("o pior caso de uma chamada cobre a saída máxima", () => {
    expect(worstCaseCallCost(3000)).toBeGreaterThanOrEqual(costMicroUsd(1000, 300));
  });

  it("monta a transcrição e corta o excesso pelo fim", () => {
    const t = buildTranscript([
      { role: "user", content: "Quanto custa?" },
      { role: "assistant", content: "  R$ 39  " },
      { role: "user", content: null },
    ]);
    expect(t).toBe("Cliente: Quanto custa?\nEva: R$ 39");
    expect(buildTranscript([{ role: "user", content: "x".repeat(9000) }]).length).toBe(6000);
  });

  it("valida a avaliação do modelo", () => {
    expect(parseEvaluation("não é json")).toBeNull();
    const e = parseEvaluation(
      JSON.stringify({
        main_objection: " preço ",
        quality_score: 9,
        stuck_stage: "preço",
        summary: "ok",
      }),
    );
    expect(e?.main_objection).toBe("preço");
    expect(e?.quality_score).toBeNull();
    expect(parseEvaluation(JSON.stringify({ quality_score: 4.4 }))?.quality_score).toBe(4);
  });

  it("agrupa os 5 principais motivos de perda ignorando acento e caixa", () => {
    const rows = [
      row("lost", "Preço alto"),
      row("lost", "preco alto"),
      row("lost", "Sem confiança"),
      row("lost", "Já tem plano"),
      row("lost", "Sumiu"),
      row("lost", "Sem resposta"),
      row("lost", "Outro motivo"),
      row("won", null),
    ];
    const top = topLossReasons(rows, 5);
    expect(top).toHaveLength(5);
    expect(top[0]).toMatchObject({ reason: "Preço alto", count: 2 });
    expect(top[0].share).toBe(29);
  });

  it("só aceita sugestões de prompt ou template e as mantém pendentes de aprovação", () => {
    const s = parseSuggestions(
      JSON.stringify({
        suggestions: [
          { kind: "prompt", title: "Tratar preço", suggestion: "Mostrar o valor por vida." },
          { kind: "x", title: "inválida", suggestion: "y" },
          { kind: "template", title: "", suggestion: "y" },
        ],
      }),
    );
    expect(s).toEqual([
      { kind: "prompt", title: "Tratar preço", suggestion: "Mostrar o valor por vida." },
    ]);
    expect(parseSuggestions(null)).toEqual([]);
  });

  it("monta o relatório curto", () => {
    const r = buildReport({
      rows: [row("lost", "Preço", 2), row("won", null, 4)],
      sampled: 3,
      costMicroUsd: 900,
      capped: true,
    });
    expect(r).toMatchObject({
      sampled: 3,
      evaluated: 2,
      won: 1,
      lost: 1,
      average_quality: 3,
      capped_by_cost: true,
    });
  });
});
