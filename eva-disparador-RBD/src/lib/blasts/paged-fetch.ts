/** PostgREST corta respostas em 1.000 linhas e a URL de `.in()` estoura acima de ~200 ids. */
export const POSTGREST_PAGE_SIZE = 1000;
export const IN_FILTER_CHUNK = 200;

type PageResult<T> = { data: T[] | null; error: unknown };

/** Lê todas as linhas, página a página, até vir uma página incompleta. */
export async function fetchAllPages<T>(
  fetchPage: (from: number, to: number) => PromiseLike<PageResult<T>>,
  pageSize = POSTGREST_PAGE_SIZE,
): Promise<{ data: T[]; error: unknown }> {
  const rows: T[] = [];
  for (let from = 0; ; from += pageSize) {
    const { data, error } = await fetchPage(from, from + pageSize - 1);
    if (error) return { data: [], error };
    const page = data ?? [];
    rows.push(...page);
    if (page.length < pageSize) return { data: rows, error: null };
  }
}

/** Consulta ids em lotes de até `IN_FILTER_CHUNK`; erro em qualquer lote falha o conjunto. */
export async function fetchInChunks<T>(
  ids: readonly string[],
  fetchChunk: (chunk: string[]) => PromiseLike<PageResult<T>>,
  chunkSize = IN_FILTER_CHUNK,
): Promise<{ data: T[]; error: unknown }> {
  const rows: T[] = [];
  for (let i = 0; i < ids.length; i += chunkSize) {
    const { data, error } = await fetchChunk(ids.slice(i, i + chunkSize));
    if (error) return { data: [], error };
    rows.push(...(data ?? []));
  }
  return { data: rows, error: null };
}
