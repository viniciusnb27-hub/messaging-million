import { describe, expect, it } from "vitest";
import { FILTER_ALL, FILTER_BAR_DEFAULT } from "@/components/eva/ds";
import { buildAttentionItems, type OverviewBlock } from "@/hooks/useExecutiveOverview";
import { C_LEVEL_SPACES } from "@/lib/eva/c-level-spaces";
import { parseDiretoriaAtencao } from "@/lib/eva/diretoria-atencao";
import {
  MONTH_PERIOD_OPTIONS,
  cockpitFilterParams,
  filterParam,
  localIsoDate,
  monthEndForPeriod,
  monthStartForPeriod,
  periodToDates,
} from "@/lib/eva/diretoria-filters";
import { formatMoneyCents } from "@/lib/eva/v11/format";

describe("filtros padrão da Diretoria", () => {
  const now = new Date("2026-10-25T21:30:00");

  it("o dia local não desloca pelo fuso (toISOString pularia para amanhã às 21h30 em UTC-3)", () => {
    expect(localIsoDate(now)).toBe("2026-10-25");
  });

  it("traduz o período para datas de São Paulo", () => {
    expect(periodToDates("hoje", now)).toEqual({ start: "2026-10-25", end: "2026-10-25" });
    expect(periodToDates("7d", now)).toEqual({ start: "2026-10-19", end: "2026-10-25" });
    expect(periodToDates("30d", now)).toEqual({ start: "2026-09-26", end: "2026-10-25" });
    expect(periodToDates("mes", now)).toEqual({ start: "2026-10-01", end: "2026-10-25" });
    expect(periodToDates("mes_anterior", now)).toEqual({ start: "2026-09-01", end: "2026-09-30" });
  });

  it("BI e Metas fecham por mês", () => {
    expect(MONTH_PERIOD_OPTIONS.map((option) => option.value)).toEqual(["mes", "mes_anterior"]);
    expect(monthStartForPeriod("mes", now)).toBe("2026-10-01");
    expect(monthStartForPeriod("mes_anterior", now)).toBe("2026-09-01");
    expect(monthEndForPeriod("mes", now)).toBe("2026-10-31");
    expect(monthEndForPeriod("mes_anterior", now)).toBe("2026-09-30");
    // Janeiro olha para dezembro do ano anterior.
    expect(monthStartForPeriod("mes_anterior", new Date("2027-01-10T10:00:00"))).toBe("2026-12-01");
  });

  it('o valor "todos" da barra vira parâmetro nulo da RPC', () => {
    expect(filterParam(FILTER_ALL)).toBeNull();
    expect(filterParam("")).toBeNull();
    expect(filterParam("ANUNCIO_META")).toBe("ANUNCIO_META");
  });

  it("monta os parâmetros do Cockpit a partir da barra", () => {
    expect(cockpitFilterParams({ ...FILTER_BAR_DEFAULT }, now)).toEqual({
      periodStart: "2026-09-26",
      periodEnd: "2026-10-25",
      productId: null,
      channel: null,
      ownerKind: null,
    });
    expect(
      cockpitFilterParams(
        {
          ...FILTER_BAR_DEFAULT,
          periodo: "hoje",
          empresa: "p1",
          canal: "WHATSAPP",
          dono: "VENDEDOR",
        },
        now,
      ),
    ).toEqual({
      periodStart: "2026-10-25",
      periodEnd: "2026-10-25",
      productId: "p1",
      channel: "WHATSAPP",
      ownerKind: "VENDEDOR",
    });
  });
});

describe("hub da Diretoria: funções dos trens 14 a 20", () => {
  const items = C_LEVEL_SPACES.flatMap((space) => space.items);

  it("Clientes ensina que o status mora ali (cortesia, degustação, paga por fora, carência)", () => {
    const clients = items.find((item) => item.href === "/crm/clientes");
    for (const word of ["cortesia", "degustação", "paga por fora", "carência", "suspenso"]) {
      expect(clients?.keywords, word).toContain(word);
    }
  });

  it("nenhum destino se repete no hub (a chave do cartão é o href dentro de cada espaço)", () => {
    for (const space of C_LEVEL_SPACES) {
      const hrefs = space.items.map((item) => item.href);
      expect(new Set(hrefs).size, space.id).toBe(hrefs.length);
    }
  });
});

describe("Visão geral: o que precisa de atenção usa as mesmas contagens do Cockpit", () => {
  const block = <T>(data: T | null): OverviewBlock<T> => ({
    data,
    isLoading: false,
    isError: false,
    enabled: true,
  });
  const empty = block(null);

  it("traz cortesia que vence, contrato suspenso e nota com erro, cada um com o destino certo", () => {
    const attention = parseDiretoriaAtencao({
      courtesy: { active: 32, ending_7d: 32 },
      overdue: { grace_days: 10, in_grace: 1, suspended: 2 },
      nfse: { error: 1 },
    });
    const items = buildAttentionItems(
      { finance: empty, commercial: empty, technology: empty, attention: block(attention) },
      formatMoneyCents,
    );
    expect(items.map((item) => [item.id, item.href])).toEqual([
      ["courtesy-ending", "/crm/clientes"],
      ["contracts-suspended", "/crm/clientes"],
      ["nfse-error", "/financeiro/notas-fiscais"],
    ]);
    expect(items[0]?.title).toBe("32 cortesias vencem em até 7 dias");
    expect(items[1]?.detail).toContain("10 dias");
  });

  it("sem contagens (RPC fora do ar) a lista segue sem esses itens", () => {
    expect(
      buildAttentionItems(
        { finance: empty, commercial: empty, technology: empty, attention: empty },
        formatMoneyCents,
      ),
    ).toEqual([]);
  });
});
