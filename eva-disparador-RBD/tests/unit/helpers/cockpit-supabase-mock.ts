import { vi } from "vitest";

/**
 * Cliente Supabase falso para os testes do cockpit e do ConversationPane: cada tabela devolve as
 * linhas combinadas, toda cadeia de filtros (select/eq/in/...) é aceita e o canal realtime é mudo.
 */
export type FakeTables = Record<string, unknown[]>;

function chain(rows: unknown[]): unknown {
  const result = { data: rows, error: null };
  const single = { data: rows[0] ?? null, error: null };
  return new Proxy(
    {},
    {
      get: (_target, prop) => {
        if (prop === "then") {
          return (resolve: (value: unknown) => unknown) => resolve(result);
        }
        if (prop === "maybeSingle" || prop === "single") {
          return () => Promise.resolve(single);
        }
        return () => chain(rows);
      },
    },
  );
}

export function createFakeSupabase(tables: FakeTables) {
  const channel = { on: () => channel, subscribe: () => channel };
  return {
    from: vi.fn((table: string) => chain(tables[table] ?? [])),
    channel: vi.fn(() => channel),
    removeChannel: vi.fn(),
    rpc: vi.fn(async () => ({ data: null, error: null })),
    functions: { invoke: vi.fn(async () => ({ data: { outcome: "sent" }, error: null })) },
  };
}
