import { readFileSync } from "node:fs";
import { describe, expect, it, vi } from "vitest";
import {
  CURSOR_SET_SQL,
  UPSERT_SQL,
  createEvaPuller,
  mapRow,
  normalizeEmail,
  normalizePhone,
  runSync,
} from "../../deploy/infrastructure/llm-node/lead-data-api/eva-contato-sync-job.mjs";

const dir = "deploy/infrastructure/llm-node/lead-data-api";

const row = (n: number, extra = {}) => ({
  origem_id: `email:${String(n).padStart(4, "0")}`,
  canal: "email",
  destino: ` Ana${n}@Exemplo.com `,
  cnpj: null,
  campanha: "Piloto",
  enviado_em: `2026-11-01T10:00:0${n}Z`,
  resultado: "delivered",
  ...extra,
});

describe("chaves canônicas", () => {
  it("normaliza e-mail e telefone", () => {
    expect(normalizeEmail(" Ana@Exemplo.COM ")).toBe("ana@exemplo.com");
    expect(normalizeEmail("sem-arroba")).toBeNull();
    expect(normalizePhone("(41) 99999-1234")).toBe("5541999991234");
    expect(normalizePhone("+55 41 3333-1234")).toBe("554133331234");
    expect(normalizePhone("123")).toBeNull();
  });

  it("mapRow descarta destino inválido e canal desconhecido", () => {
    expect(mapRow(row(1))).toMatchObject({
      chave_tipo: "email",
      chave: "ana1@exemplo.com",
      origem: "eva",
    });
    expect(mapRow(row(1, { destino: "x" }))).toBeNull();
    expect(mapRow(row(1, { canal: "sms" }))).toBeNull();
    expect(
      mapRow(row(1, { canal: "whatsapp", destino: "41999991234", cnpj: "12345678000190" })),
    ).toMatchObject({ chave_tipo: "telefone", chave: "5541999991234", cnpj: "12345678000190" });
  });
});

function fakePool() {
  const calls: string[] = [];
  let state: { enviado_em: string; origem_id: string } | null = null;
  const client = {
    query: vi.fn(async (sql: string, params?: unknown[]) => {
      calls.push(sql.trim().split(/\s/)[0]);
      if (sql === CURSOR_SET_SQL) {
        state = { enviado_em: params![1] as string, origem_id: params![2] as string };
      }
      return { rows: [] };
    }),
    release: vi.fn(),
  };
  return {
    calls,
    client,
    getState: () => state,
    pool: {
      query: vi.fn(async () => ({ rows: state ? [state] : [] })),
      connect: vi.fn(async () => client),
    },
  };
}

describe("runSync", () => {
  it("grava em lotes, avança o cursor e para quando acaba", async () => {
    const fake = fakePool();
    const all = [row(1), row(2), row(3)];
    const pull = vi.fn(async ({ afterOrigemId, limit }) => {
      const start = afterOrigemId ? all.findIndex((r) => r.origem_id === afterOrigemId) + 1 : 0;
      return all.slice(start, start + limit);
    });
    const stats = await runSync({ pull, pool: fake.pool as never, batch: 2 });
    expect(stats).toEqual({ batches: 2, pulled: 3, written: 3, skipped: 0 });
    expect(fake.getState()?.origem_id).toBe("email:0003");
    expect(fake.calls.filter((c) => c === "begin")).toHaveLength(2);
    expect(fake.calls.filter((c) => c === "commit")).toHaveLength(2);
  });

  it("falha no meio faz rollback e não avança o cursor", async () => {
    const fake = fakePool();
    fake.client.query.mockImplementation(async (sql: string) => {
      if (sql === UPSERT_SQL) throw new Error("boom");
      return { rows: [] };
    });
    await expect(runSync({ pull: async () => [row(1)], pool: fake.pool as never })).rejects.toThrow(
      "boom",
    );
    expect(fake.client.query).toHaveBeenCalledWith("rollback");
    expect(fake.client.query).not.toHaveBeenCalledWith(CURSOR_SET_SQL, expect.anything());
    expect(fake.client.release).toHaveBeenCalled();
  });

  it("linha inválida é pulada mas o cursor passa por ela", async () => {
    const fake = fakePool();
    const pull = vi
      .fn()
      .mockResolvedValueOnce([row(1, { destino: "x" })])
      .mockResolvedValue([]);
    const stats = await runSync({ pull, pool: fake.pool as never });
    expect(stats).toMatchObject({ pulled: 1, written: 0, skipped: 1 });
    expect(fake.getState()?.origem_id).toBe("email:0001");
  });
});

describe("createEvaPuller", () => {
  it("chama a RPC com service key e cursor", async () => {
    const fetchImpl = vi.fn(async () => new Response("[]", { status: 200 }));
    await createEvaPuller({ baseUrl: "https://x.supabase.co/", serviceKey: "k", fetchImpl })({
      afterEnviadoEm: null,
      afterOrigemId: null,
      limit: 10,
    });
    const [url, init] = fetchImpl.mock.calls[0] as unknown as [string, RequestInit];
    expect(url).toBe("https://x.supabase.co/rest/v1/rpc/eva_contato_registro_pull");
    expect(JSON.parse(String(init.body))).toEqual({
      p_after_enviado_em: null,
      p_after_origem_id: null,
      p_limit: 10,
    });
    const bad = vi.fn(async () => new Response("no", { status: 401 }));
    await expect(
      createEvaPuller({ baseUrl: "https://x", serviceKey: "k", fetchImpl: bad })({
        afterEnviadoEm: null,
        afterOrigemId: null,
        limit: 1,
      }),
    ).rejects.toThrow("eva_pull_http_401");
  });
});

describe("SQL", () => {
  it("Cofre: tabela idempotente, view do último contato e nada destrutivo", () => {
    const sql = readFileSync(`${dir}/create-contato-registro.sql`, "utf8");
    expect(sql).toContain("create table if not exists eva_base.contato_registro");
    expect(sql).toContain("unique (origem, origem_id)");
    expect(sql).toContain("create or replace view eva_base.ultimo_contato");
    expect(sql).not.toMatch(/drop\s+(table|schema)|delete\s+from|truncate/i);
    expect(sql).not.toMatch(/receita_/);
  });

  it("migration: RPC só service_role, sem DEFINER", () => {
    const sql = readFileSync(
      "supabase/migrations/20261103300000_eva_contato_registro_pull.sql",
      "utf8",
    );
    expect(sql).toMatch(/revoke all on function public\.eva_contato_registro_pull/);
    expect(sql).toMatch(/to service_role/);
    expect(sql).not.toMatch(/security definer/i);
  });

  it("job fica desligado sem a chave", () => {
    expect(readFileSync(`${dir}/eva-contato-sync-job.mjs`, "utf8")).toContain(
      'EVA_CONTATO_SYNC_ENABLED !== "true"',
    );
  });
});
