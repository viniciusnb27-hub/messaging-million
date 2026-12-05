/**
 * Prepara o texto de busca para o filtro `or(...ilike...)` do PostgREST: tira vírgula,
 * parêntese, aspas e curinga, que quebrariam a sintaxe do filtro ou ampliariam a busca.
 */
export function sanitizeSearch(raw: string): string {
  return raw
    .replace(/[^\p{L}\p{N}\s+@._-]/gu, "")
    .replace(/\s+/g, " ")
    .trim()
    .slice(0, 60);
}
