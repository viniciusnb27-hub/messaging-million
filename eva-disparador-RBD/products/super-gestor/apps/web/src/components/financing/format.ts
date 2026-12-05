/** Formata centavos (bigint) como "R$ 1.234,56" sem converter para float. */
export function formatCentsBRL(cents: bigint): string {
  const negative = cents < 0n;
  const absolute = negative ? -cents : cents;
  const reais = new Intl.NumberFormat("pt-BR", { useGrouping: true }).format(absolute / 100n);
  const centavos = String(absolute % 100n).padStart(2, "0");
  return `${negative ? "-" : ""}R$ ${reais},${centavos}`;
}

/** "2026-11-05" -> "05/11/2026". */
export function formatIsoDate(iso: string): string {
  const [year, month, day] = iso.split("-");
  if (!year || !month || !day) return iso;
  return `${day}/${month}/${year}`;
}
