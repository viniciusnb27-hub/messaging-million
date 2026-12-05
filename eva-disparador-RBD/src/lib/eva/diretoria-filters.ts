import { useQuery } from "@tanstack/react-query";
import { supabase } from "@/integrations/supabase/client";
import {
  FILTER_ALL,
  PERIOD_OPTIONS,
  type FilterBarValue,
  type FilterOption,
} from "@/components/eva/ds/filter-options";
import { OWNER_KINDS, OWNER_KIND_LABELS } from "@/lib/eva/lead-ownership";
import { periodRange } from "@/lib/eva/period-range";

/**
 * Filtros padrão da Diretoria (produto, período, canal, dono e status) ligados às telas do
 * Cockpit, do BI e das Metas. A barra e as opções vêm do design system (components/eva/ds);
 * aqui ficam só a tradução para datas e parâmetros das RPCs.
 */

/** Dia local "AAAA-MM-DD" (não usa toISOString, que desloca o dia pelo fuso). */
export function localIsoDate(date: Date): string {
  const month = String(date.getMonth() + 1).padStart(2, "0");
  const day = String(date.getDate()).padStart(2, "0");
  return `${date.getFullYear()}-${month}-${day}`;
}

/** Janela de datas do filtro de período, nas duas pontas em "AAAA-MM-DD" (ou nulas em "todo"). */
export function periodToDates(value: string, now = new Date()) {
  const range = periodRange(value, now);
  return {
    start: range.start ? localIsoDate(range.start) : null,
    end: range.end ? localIsoDate(range.end) : null,
  };
}

/** BI e Metas fecham por mês: só "Este mês" e "Mês anterior". */
export const MONTH_PERIOD_OPTIONS: FilterOption[] = PERIOD_OPTIONS.filter((option) =>
  ["mes", "mes_anterior"].includes(option.value),
);

/** Primeiro dia do mês do filtro ("mes" ou "mes_anterior") como "AAAA-MM-01". */
export function monthStartForPeriod(value: string, now = new Date()): string {
  const base = value === "mes_anterior" ? new Date(now.getFullYear(), now.getMonth() - 1, 1) : now;
  return localIsoDate(new Date(base.getFullYear(), base.getMonth(), 1));
}

export function monthEndForPeriod(value: string, now = new Date()): string {
  const base = value === "mes_anterior" ? new Date(now.getFullYear(), now.getMonth() - 1, 1) : now;
  return localIsoDate(new Date(base.getFullYear(), base.getMonth() + 1, 0));
}

export const OWNER_FILTER_OPTIONS: FilterOption[] = OWNER_KINDS.map((kind) => ({
  value: kind,
  label: OWNER_KIND_LABELS[kind],
}));

/** Valor da barra -> parâmetro de RPC (o "todos" vira nulo). */
export function filterParam(value: string): string | null {
  return value === FILTER_ALL || value === "" ? null : value;
}

export function cockpitFilterParams(value: FilterBarValue, now = new Date()) {
  const dates = periodToDates(value.periodo, now);
  return {
    periodStart: dates.start,
    periodEnd: dates.end,
    productId: filterParam(value.empresa),
    channel: filterParam(value.canal),
    ownerKind: filterParam(value.dono),
  };
}

/** Produtos ativos do catálogo, para o filtro de produto. */
export function useDiretoriaProducts() {
  return useQuery({
    queryKey: ["diretoria-products"],
    staleTime: 5 * 60_000,
    queryFn: async (): Promise<FilterOption[]> => {
      const table = supabase as unknown as {
        from(name: string): {
          select(columns: string): {
            eq(
              column: string,
              value: string,
            ): {
              order(column: string): PromiseLike<{ data: unknown; error: unknown }>;
            };
          };
        };
      };
      const { data, error } = await table
        .from("eva_products")
        .select("id, name")
        .eq("status", "active")
        .order("name");
      if (error) throw error;
      return ((data ?? []) as Array<{ id: string; name: string }>).map((product) => ({
        value: product.id,
        label: product.name,
      }));
    },
  });
}
