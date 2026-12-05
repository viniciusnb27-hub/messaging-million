import { formatBRL } from "@yatta/domain";

export function money(cents: bigint): string {
  return formatBRL(cents);
}

/** Valor compacto para cartões: R$ 1,24 mi, R$ 86,4 mil, R$ 950,00. */
export function compactMoney(cents: bigint): string {
  const negative = cents < 0n;
  const absolute = negative ? -cents : cents;
  const sign = negative ? "-" : "";
  const format = (value: number, unit: string) =>
    `${sign}R$ ${new Intl.NumberFormat("pt-BR", { maximumFractionDigits: value >= 100 ? 0 : value >= 10 ? 1 : 2 }).format(value)} ${unit}`;
  if (absolute >= 100_000_000n) return format(Number(absolute / 10_000n) / 10_000, "mi");
  if (absolute >= 100_000n) return format(Number(absolute / 10n) / 10_000, "mil");
  return formatBRL(cents);
}

/** "2026-11-05" -> "05/11". Com ano: "05/11/2026". */
export function shortDate(iso: string, withYear = false): string {
  const [year, month, day] = iso.slice(0, 10).split("-");
  if (!year || !month || !day) return iso || "—";
  return withYear ? `${day}/${month}/${year}` : `${day}/${month}`;
}

export function dueLabel(daysUntilDue: number): string {
  if (daysUntilDue <= 0) return "Hoje";
  if (daysUntilDue === 1) return "Amanhã";
  return `Em ${daysUntilDue} dias`;
}

export function plural(count: number, singular: string, pluralForm: string): string {
  return `${new Intl.NumberFormat("pt-BR").format(count)} ${count === 1 ? singular : pluralForm}`;
}

export function monthName(iso: string): string {
  const [year, month] = iso.split("-").map(Number);
  if (!year || !month) return "";
  return new Intl.DateTimeFormat("pt-BR", { month: "long", timeZone: "UTC" }).format(
    new Date(Date.UTC(year, month - 1, 1)),
  );
}
