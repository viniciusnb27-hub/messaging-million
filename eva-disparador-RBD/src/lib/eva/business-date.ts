// Datas "de negócio" da Eva são sempre no fuso de São Paulo.
// `new Date().toISOString().slice(0, 10)` devolve o dia em UTC, que a partir
// das 21h (horário de Brasília) já é o dia seguinte. Use estas funções para
// preencher competência, vencimento e início de semana.

export const EVA_BUSINESS_TIME_ZONE = "America/Sao_Paulo";

const dateOnlyFormatter = new Intl.DateTimeFormat("en-CA", {
  timeZone: EVA_BUSINESS_TIME_ZONE,
  year: "numeric",
  month: "2-digit",
  day: "2-digit",
});

/** Dia civil em São Paulo, no formato YYYY-MM-DD. */
export function businessDateOnly(date: Date = new Date()): string {
  return dateOnlyFormatter.format(date);
}

/** Dia civil em São Paulo somado de `days` dias, no formato YYYY-MM-DD. */
export function businessDatePlusDays(days: number, date: Date = new Date()): string {
  const [year, month, day] = businessDateOnly(date).split("-").map(Number);
  return new Date(Date.UTC(year, month - 1, day + days)).toISOString().slice(0, 10);
}

/** Segunda-feira da semana (em São Paulo) que contém `date`, no formato YYYY-MM-DD. */
export function businessWeekStart(date: Date = new Date()): string {
  const [year, month, day] = businessDateOnly(date).split("-").map(Number);
  const utcMidnight = new Date(Date.UTC(year, month - 1, day));
  const offsetToMonday = (utcMidnight.getUTCDay() + 6) % 7;
  return new Date(Date.UTC(year, month - 1, day - offsetToMonday)).toISOString().slice(0, 10);
}

const shortDateFormatter = new Intl.DateTimeFormat("pt-BR", {
  timeZone: EVA_BUSINESS_TIME_ZONE,
  dateStyle: "short",
});

/**
 * Data curta (dd/mm/aaaa) para tela. Aceita data pura (`2026-10-25`) ou
 * timestamp (`2026-10-25T02:00:00+00:00`, mostrado no dia de São Paulo).
 * Valor vazio ou inválido vira `fallback` em vez de lançar `RangeError`.
 */
export function formatBusinessDate(
  value: string | null | undefined,
  fallback = "Sem data",
): string {
  if (!value) return fallback;
  const dateOnly = /^\d{4}-\d{2}-\d{2}$/.test(value);
  const date = new Date(dateOnly ? `${value}T12:00:00-03:00` : value);
  if (Number.isNaN(date.getTime())) return fallback;
  return shortDateFormatter.format(date);
}

/**
 * Último dia coberto (São Paulo, YYYY-MM-DD) de um período pago cujo fim é
 * exclusivo, como `coverageUntil` (00:00 de São Paulo do próximo vencimento).
 * Formatar o próprio fim mostraria um dia a mais.
 */
export function businessLastCoveredDay(exclusiveEnd: string): string | null {
  const end = Date.parse(exclusiveEnd);
  return Number.isFinite(end) ? businessDateOnly(new Date(end - 1)) : null;
}

/**
 * `due` (data pura ou timestamp; só os 10 primeiros caracteres contam) é anterior ao
 * dia `today` (YYYY-MM-DD)? Compara texto: `new Date("YYYY-MM-DD")` é UTC e a
 * tarefa de hoje apareceria atrasada.
 */
export function isDateBefore(due: string, today: string): boolean {
  // Data pura (YYYY-MM-DD) compara como texto. Timestamp vira o dia civil de São Paulo antes:
  // "2026-11-10T01:00:00Z" é 09/11 22h em SP, não dia 10.
  if (/^\d{4}-\d{2}-\d{2}$/.test(due)) return due < today;
  const parsed = new Date(due);
  if (Number.isNaN(parsed.getTime())) return due.slice(0, 10) < today;
  return businessDateOnly(parsed) < today;
}

/**
 * Valor para `<input type="datetime-local">` (YYYY-MM-DDTHH:mm) na hora local do
 * navegador. `toISOString().slice(0, 16)` seria UTC: o campo abre 3h no futuro.
 */
export function localDateTimeInputValue(date: Date = new Date()): string {
  const pad = (n: number) => String(n).padStart(2, "0");
  return `${date.getFullYear()}-${pad(date.getMonth() + 1)}-${pad(date.getDate())}T${pad(date.getHours())}:${pad(date.getMinutes())}`;
}

/** Texto de `datetime-local` (hora local) para ISO UTC; null se vazio ou inválido. */
export function localDateTimeInputToIso(value: string): string | null {
  if (!value.trim()) return null;
  const date = new Date(value);
  return Number.isNaN(date.getTime()) ? null : date.toISOString();
}
