export function formatMoneyCents(value: number | null | undefined) {
  return new Intl.NumberFormat("pt-BR", {
    style: "currency",
    currency: "BRL",
    minimumFractionDigits: 2,
  }).format((value ?? 0) / 100);
}

export function formatMoneyValue(value: number | null | undefined) {
  return new Intl.NumberFormat("pt-BR", {
    style: "currency",
    currency: "BRL",
    minimumFractionDigits: 2,
  }).format(value ?? 0);
}

export function parseMoneyValueInput(input: string) {
  let normalized = input.trim().replace(/\s/g, "").replace(/^R\$/i, "");
  if (!normalized) return null;

  if (normalized.includes(",") && normalized.includes(".")) {
    normalized = normalized.replace(/\./g, "").replace(",", ".");
  } else if (normalized.includes(",")) {
    normalized = normalized.replace(",", ".");
  } else if (/^\d{1,3}(?:\.\d{3})+$/.test(normalized)) {
    normalized = normalized.replace(/\./g, "");
  }

  if (!/^\d+(?:\.\d{1,2})?$/.test(normalized)) return null;
  const value = Number(normalized);
  return Number.isFinite(value) && value >= 0 ? value : null;
}

/** Brazilian decimal comma: 12,5%. */
export function formatPercent(value: number | null | undefined, digits = 1) {
  const number = Number.isFinite(value) ? (value as number) : 0;
  return `${new Intl.NumberFormat("pt-BR", {
    minimumFractionDigits: digits,
    maximumFractionDigits: digits,
  }).format(number)}%`;
}

/** "2026-10-16" (or a timestamp) as "16/10/2026"; anything else is returned untouched. */
export function formatDateBR(value: string | null | undefined) {
  if (!value) return "—";
  const match = /^(\d{4})-(\d{2})-(\d{2})/.exec(value);
  return match ? `${match[3]}/${match[2]}/${match[1]}` : value;
}

/** A period as the owner reads it: "01/10/2026 a 31/10/2026". */
export function formatPeriodBR(start: string, end: string) {
  return `${formatDateBR(start)} a ${formatDateBR(end)}`;
}

export function isoDateOnly(date: Date) {
  return date.toISOString().slice(0, 10);
}

export function currentMonthRange(now = new Date()) {
  const start = new Date(now.getFullYear(), now.getMonth(), 1);
  const end = new Date(now.getFullYear(), now.getMonth() + 1, 0);
  return { start: isoDateOnly(start), end: isoDateOnly(end) };
}
