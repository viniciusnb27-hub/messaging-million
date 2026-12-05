import { describe, expect, it } from "vitest";
import {
  RECONCILIATION_LIST_HREF,
  badgeText,
  parseReconciliationAlerts,
  severityLabel,
} from "@/lib/eva/finance/reconciliation-alerts";
import { parseDiretoriaAtencao } from "@/lib/eva/diretoria-atencao";
import { buildAttentionItems } from "@/hooks/useExecutiveOverview";

describe("alertas da conciliação de hora em hora", () => {
  it("entende a resposta vazia e a resposta cheia", () => {
    expect(parseReconciliationAlerts(null)).toEqual({
      enabled: false,
      lastRunAt: null,
      open: 0,
      blocking: 0,
      alerts: [],
    });
    const parsed = parseReconciliationAlerts({
      enabled: true,
      lastRunAt: "2026-10-28T12:00:00Z",
      open: 2,
      blocking: 1,
      alerts: [
        { id: "a", code: "x", severity: "BLOCKING", label: "Cobrança aberta", count: 2 },
        { id: "b", code: "y", severity: "estranha", count: "3" },
      ],
    });
    expect(parsed.open).toBe(2);
    expect(parsed.alerts[0]).toMatchObject({ severity: "BLOCKING", count: 2 });
    // Gravidade desconhecida vira "conferir"; contagem em texto vira número.
    expect(parsed.alerts[1]).toMatchObject({ severity: "WARNING", count: 3 });
    expect(parsed.alerts[1].label).toBe("Divergência na conciliação");
  });

  it("rotula a gravidade em português e limita o selo", () => {
    expect(severityLabel("BLOCKING")).toBe("Urgente");
    expect(severityLabel("ERROR")).toBe("Importante");
    expect(severityLabel("WARNING")).toBe("Conferir");
    expect(badgeText(0)).toBeNull();
    expect(badgeText(-3)).toBeNull();
    expect(badgeText(7)).toBe("7");
    expect(badgeText(250)).toBe("99+");
  });

  it("a contagem da Diretoria separa os alertas da conciliação das pendências de dados", () => {
    const atencao = parseDiretoriaAtencao({
      data_quality_open: 6,
      finance_reconciliation: { open: 2, blocking: 1, errors: 1 },
    });
    expect(atencao.financeReconciliation).toEqual({ open: 2, blocking: 1, errors: 1 });
    expect(atencao.dataQualityOpen).toBe(4);
    expect(parseDiretoriaAtencao({ data_quality_open: 1 }).dataQualityOpen).toBe(1);
    expect(parseDiretoriaAtencao(null).financeReconciliation.open).toBe(0);
  });

  it("entra em 'Precisa de atenção' com 1 clique para a lista do Financeiro", () => {
    const attention = parseDiretoriaAtencao({
      finance_reconciliation: { open: 3, blocking: 0, errors: 0 },
    });
    const empty = { isLoading: false, isError: false, data: null, queries: [] };
    const items = buildAttentionItems(
      {
        finance: empty,
        commercial: empty,
        technology: empty,
        attention: { ...empty, data: attention },
        cockpit: empty,
      } as unknown as Parameters<typeof buildAttentionItems>[0],
      (cents) => String(cents),
    );
    const item = items.find((entry) => entry.id === "finance-reconciliation");
    expect(item).toBeDefined();
    expect(item?.href).toBe(RECONCILIATION_LIST_HREF);
    expect(item?.title).toBe("3 divergências na conciliação do financeiro");
    expect(item?.tone).toBe("warning");
    const urgent = buildAttentionItems(
      {
        finance: empty,
        commercial: empty,
        technology: empty,
        attention: {
          ...empty,
          data: parseDiretoriaAtencao({
            finance_reconciliation: { open: 1, blocking: 1, errors: 0 },
          }),
        },
        cockpit: empty,
      } as unknown as Parameters<typeof buildAttentionItems>[0],
      (cents) => String(cents),
    ).find((entry) => entry.id === "finance-reconciliation");
    expect(urgent?.title).toBe("1 divergência na conciliação do financeiro");
    expect(urgent?.tone).toBe("danger");
  });
});
