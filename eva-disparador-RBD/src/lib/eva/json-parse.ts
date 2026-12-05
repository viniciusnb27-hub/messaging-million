// Leitura defensiva do JSON que as RPCs devolvem (usada pelos painéis de anúncio e ROAS).
export const rec = (value: unknown): Record<string, unknown> =>
  value && typeof value === "object" && !Array.isArray(value)
    ? (value as Record<string, unknown>)
    : {};
export const num = (value: unknown) => {
  const parsed = Number(value);
  return Number.isFinite(parsed) ? parsed : 0;
};
export const numOrNull = (value: unknown) =>
  value === null || value === undefined || !Number.isFinite(Number(value)) ? null : Number(value);
export const str = (value: unknown) => (typeof value === "string" ? value : null);
