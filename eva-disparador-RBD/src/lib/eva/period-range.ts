import { endOfDay, startOfDay, startOfMonth, subDays, subMonths, endOfMonth } from "date-fns";
import { FILTER_ALL, PERIOD_OPTIONS, type FilterOption } from "@/components/eva/ds/filter-options";

/** "Todo o período": a Diretoria também precisa ver o histórico inteiro. */
export const PERIOD_ALL = "todo";

export const PERIOD_OPTIONS_WITH_ALL: FilterOption[] = [
  ...PERIOD_OPTIONS,
  { value: PERIOD_ALL, label: "Todo o período" },
];

export type PeriodRange = { start: Date | null; end: Date | null };

/**
 * Janela de datas de um valor do filtro padrão de período (hoje, 7d, 30d, mes, mes_anterior).
 * Os dias contam no relógio de quem abre a tela (a Diretoria está no Brasil). Valor
 * desconhecido ou "todo" não limita nada.
 */
export function periodRange(value: string, now = new Date()): PeriodRange {
  switch (value) {
    case "hoje":
      return { start: startOfDay(now), end: endOfDay(now) };
    case "7d":
      return { start: startOfDay(subDays(now, 6)), end: endOfDay(now) };
    case "30d":
      return { start: startOfDay(subDays(now, 29)), end: endOfDay(now) };
    case "mes":
      return { start: startOfMonth(now), end: endOfDay(now) };
    case "mes_anterior": {
      const previous = subMonths(now, 1);
      return { start: startOfMonth(previous), end: endOfMonth(previous) };
    }
    default:
      return { start: null, end: null };
  }
}

export function isAllValue(value: string) {
  return value === FILTER_ALL || value === "";
}
