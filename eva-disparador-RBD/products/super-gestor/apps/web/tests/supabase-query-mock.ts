/**
 * Consulta falsa do supabase-js para os testes jsdom (frente J3). Cada
 * `from(tabela)` devolve uma promessa com os métodos de filtro; o resultado é
 * calculado depois dos filtros, pelo `handler` do teste.
 */
export type QueryFilter = [kind: "eq" | "in", column: string, value: unknown];
export type QueryResult = { data: unknown; error: unknown };
export type QueryHandler = (
  table: string,
  filters: QueryFilter[],
  mode: "list" | "single",
) => QueryResult;

export interface FakeQuery extends Promise<QueryResult> {
  select: (columns?: string) => FakeQuery;
  eq: (column: string, value: unknown) => FakeQuery;
  in: (column: string, value: unknown) => FakeQuery;
  order: (column: string, options?: unknown) => FakeQuery;
  limit: (count: number) => FakeQuery;
  maybeSingle: () => Promise<QueryResult>;
}

export function fakeFrom(handler: QueryHandler) {
  return (table: string): FakeQuery => {
    const filters: QueryFilter[] = [];
    let mode: "list" | "single" = "list";
    const promise = new Promise<QueryResult>((resolve) => {
      // Os filtros entram de forma síncrona; o resultado sai no microtask.
      queueMicrotask(() => resolve(handler(table, filters, mode)));
    });
    const query = Object.assign(promise, {
      select: () => query,
      eq: (column: string, value: unknown) => {
        filters.push(["eq", column, value]);
        return query;
      },
      in: (column: string, value: unknown) => {
        filters.push(["in", column, value]);
        return query;
      },
      order: () => query,
      limit: () => query,
      maybeSingle: () => {
        mode = "single";
        return promise;
      },
    }) as FakeQuery;
    return query;
  };
}

/** Valor do filtro `eq` de uma coluna. */
export function eqValue(filters: QueryFilter[], column: string): unknown {
  return filters.find(([kind, name]) => kind === "eq" && name === column)?.[2];
}
