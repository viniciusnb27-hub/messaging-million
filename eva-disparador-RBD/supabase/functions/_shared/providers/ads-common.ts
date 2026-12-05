// Peças comuns dos adaptadores de anúncio (Meta e Google): o corte de dia é sempre o de
// São Paulo (UTC-3, sem horário de verão desde 2019), para o gasto cair no mesmo dia nas
// duas plataformas e no relatório de retorno (eva_roas_report).

const DAY_MS = 86_400_000;
const SAO_PAULO_OFFSET_MS = 3 * 3_600_000;

/** Dia civil de São Paulo (YYYY-MM-DD), `back` dias antes de `now`. */
export function saoPauloDay(now: Date, back = 0): string {
  return new Date(now.getTime() - SAO_PAULO_OFFSET_MS - back * DAY_MS).toISOString().slice(0, 10);
}

/** Janela dos últimos `daysBack` dias (1 a 31), terminando hoje em São Paulo. */
export function dateWindow(now: Date, daysBack: number): { since: string; until: string } {
  const days = Math.min(Math.max(Math.trunc(daysBack) || 3, 1), 31);
  return { since: saoPauloDay(now, days - 1), until: saoPauloDay(now) };
}
