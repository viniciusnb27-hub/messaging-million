import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";
import {
  canonicalPhone,
  createRpcFetcher,
  normalizeRow,
  runSync,
  sha256Hex,
} from "../../deploy/infrastructure/llm-node/lead-data-api/eva-supressao-sync-job.mjs";

const dir = "deploy/infrastructure/llm-node/lead-data-api";
const sql = readFileSync(`${dir}/create-supressao.sql`, "utf8");
const migration = readFileSync(
  "supabase/migrations/20261106100000_eva_cofre_supressao_pull.sql",
  "utf8",
);

const base = {
  chave: "crm:1",
  ocorrido_em: "2026-11-01T10:00:00Z",
  origem: "eva_crm",
  canal: "email",
  cnpj: null,
  email: " Fulano@Exemplo.COM ",
  destination_hash: null,
  motivo: "unsubscribe",
};

describe("normalização", () => {
  it("e-mail em lower(btrim) e hash sha256 do e-mail", () => {
    const n = normalizeRow(base)!;
    expect(n.email).toBe("fulano@exemplo.com");
    expect(n.destination_hash).toBe(sha256Hex("fulano@exemplo.com"));
  });
  it("hash vindo da EVA é preservado; CNPJ só com 14 dígitos", () => {
    const hash = "a".repeat(64);
    const n = normalizeRow({
      ...base,
      email: null,
      cnpj: "12.345.678/0001-90",
      destination_hash: hash,
    })!;
    expect(n.destination_hash).toBe(hash);
    expect(n.cnpj).toBe("12345678000190");
    expect(normalizeRow({ ...base, email: null, cnpj: "123", destination_hash: null })).toBeNull();
  });
  it("rejeita canal inválido, chave vazia e data inválida", () => {
    expect(normalizeRow({ ...base, canal: "fax" })).toBeNull();
    expect(normalizeRow({ ...base, chave: "" })).toBeNull();
    expect(normalizeRow({ ...base, ocorrido_em: "x" })).toBeNull();
  });
  it("telefone canônico põe o nono dígito só em móvel", () => {
    expect(canonicalPhone("+55 (11) 8888-7777")).toBe("5511988887777");
    expect(canonicalPhone("551132223333")).toBe("551132223333");
    expect(canonicalPhone("5511999998888@s.whatsapp.net")).toBe("5511999998888");
  });
});

describe("contrato SQL", () => {
  it("cria supressao idempotente com chave canônica e unicidade da origem", () => {
    expect(sql).toMatch(/create table if not exists eva_base\.supressao /);
    expect(sql).toMatch(/unique \(origem, origem_ref\)/);
    expect(sql).toMatch(/'email', 'whatsapp', 'sms', 'ligacao', 'todos'/);
    expect(sql).toMatch(/eva_base\.suprimido/);
    expect(sql).not.toMatch(/drop |alter table eva_base\.receita_/i);
  });
  it("RPC da EVA é só service_role e mesma regra de hash/telefone", () => {
    expect(migration).toMatch(/security invoker/);
    expect(migration).toMatch(/revoke all on function[\s\S]*from public, anon, authenticated/);
    expect(migration).toMatch(/grant execute on function[\s\S]*to service_role/);
    expect(migration).toContain("private.eva_br_mobile_ninth_digit(c.lead_digits)");
    expect(migration).toMatch(/status in \('unsubscribed', 'suppressed'\)/);
  });
});

function fakePool(cursor: { ultimo_ts: string; ultima_chave: string } | null) {
  const calls: { sql: string; params?: unknown[] }[] = [];
  let cur = cursor;
  const client = {
    async query(q: string, params?: unknown[]) {
      calls.push({ sql: q, params });
      if (q.includes("from eva_base.supressao_cursor")) return { rows: cur ? [cur] : [] };
      if (q.includes("insert into eva_base.supressao_cursor"))
        cur = { ultimo_ts: params![1] as string, ultima_chave: params![2] as string };
      return { rows: [], rowCount: (params?.[0] as unknown[] | undefined)?.length ?? 0 };
    },
    release() {},
  };
  return { pool: { connect: async () => client }, calls };
}

describe("runSync", () => {
  it("grava página, avança o cursor e para na página curta", async () => {
    const { pool, calls } = fakePool(null);
    const pages = [[base, { ...base, chave: "crm:2", canal: "fax" }], []];
    const seen: unknown[] = [];
    const out = await runSync({
      pool,
      batch: 5,
      fetchPage: async (a: unknown) => (seen.push(a), pages.shift() ?? []),
    });
    expect(out).toEqual({ inserted: 1, skipped: 1, pages: 1 });
    expect(seen[0]).toMatchObject({ afterTs: "-infinity", afterKey: "" });
    const cursor = calls.find((c) => c.sql.includes("insert into eva_base.supressao_cursor"))!;
    expect(cursor.params).toEqual(["eva", "2026-11-01T10:00:00.000Z", "crm:2"]);
    expect(calls.map((c) => c.sql.trim().split(/\s/)[0])).toContain("commit");
  });
  it("RPC com erro HTTP falha sem vazar corpo", async () => {
    const f = createRpcFetcher({
      url: "https://x.supabase.co/",
      key: "k",
      fetchImpl: (async () => ({ ok: false, status: 401 })) as unknown as typeof fetch,
    });
    await expect(f({ afterTs: "-infinity", afterKey: "", limit: 1 })).rejects.toThrow(
      "EVA_RPC_HTTP_401",
    );
  });
});
