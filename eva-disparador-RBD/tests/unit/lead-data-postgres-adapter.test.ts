import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";
import {
  CONTACTS_SQL,
  ContactsRequestError,
  VALID_DDDS,
  cleanName,
  createContactsAdapter,
  normalizeCity,
  normalizeMobile,
  parseContactsRequest,
} from "../../deploy/infrastructure/llm-node/lead-data-api/postgres-adapter.mjs";

const dir = "deploy/infrastructure/llm-node/lead-data-api";
const server = readFileSync(`${dir}/server.mjs`, "utf8");
const adapterSource = readFileSync(`${dir}/postgres-adapter.mjs`, "utf8");
const roleSql = readFileSync(`${dir}/create-readonly-role.sql`, "utf8");

type Call = { sql: string; params?: unknown[] };
function fakePool(windows: Array<Array<Record<string, unknown>>>) {
  const calls: Call[] = [];
  let released = 0;
  let next = 0;
  const client = {
    async query(sql: string, params?: unknown[]) {
      calls.push({ sql, params });
      if (sql === CONTACTS_SQL) return { rows: windows[next++] ?? [] };
      return { rows: [] };
    },
    release() {
      released += 1;
    },
  };
  return { pool: { connect: async () => client }, calls, released: () => released };
}

const row = (n: number, extra: Record<string, unknown> = {}) => ({
  cnpj_digits: String(n).padStart(14, "0"),
  nome_fantasia: "",
  razao_social: "MARIA DA SILVA 12345678901",
  cnae_fiscal_principal: "9602501",
  uf: "AC",
  cidade: "RIO BRANCO",
  ddd1: "68",
  telefone1: "98765432",
  ddd2: "",
  telefone2: "",
  ...extra,
});

describe("celular e nome", () => {
  it("normaliza para 55 + DDD + 9 + 8 dígitos e descarta fixo e lixo", () => {
    expect(normalizeMobile("68", "98765432")).toBe("5568998765432");
    expect(normalizeMobile("11", "987654321")).toBe("5511987654321");
    expect(normalizeMobile("11", "71234567")).toBe("5511971234567");
    expect(normalizeMobile("11", "31234567")).toBeNull(); // fixo
    expect(normalizeMobile("00", "98765432")).toBeNull(); // DDD inexistente
    expect(normalizeMobile("11", "99999999")).toBeNull(); // número repetido
    expect(normalizeMobile("11", "")).toBeNull();
    expect(normalizeMobile("11", "9876543")).toBeNull();
    expect(VALID_DDDS).toHaveLength(67);
  });

  it("nunca deixa o CPF da razão social sair", () => {
    expect(cleanName("", "MARIA DA SILVA 12345678901")).toBe("MARIA DA SILVA");
    expect(cleanName("PADARIA DO ZE", "ZE 12345678901")).toBe("PADARIA DO ZE");
    expect(cleanName("", "JOSE 123.456.789-01")).toBe("JOSE");
  });

  it("normaliza cidade como a Receita escreve", () => {
    expect(normalizeCity("  São Paulo ")).toBe("SAO PAULO");
    expect(normalizeCity("Espigão d’Oeste")).toBe("ESPIGAO D'OESTE");
  });
});

describe("pedido contacts", () => {
  it("valida filtros, limite e cursor", () => {
    const req = parseContactsRequest({
      filters: {
        source: "RECEITA",
        mei: "YES",
        activeOnly: true,
        phone: "VALID_MOBILE",
        uf: "ac",
        city: "Rio Branco",
        cnae: "96",
      },
      limit: 999,
      cursor: "00999999999999",
    });
    expect(req).toMatchObject({
      uf: "AC",
      city: "RIO BRANCO",
      cnaeLo: "9600000",
      cnaeHi: "9699999",
      limit: 200,
    });
    expect(req.cursorBasico).toBe(999999);
  });

  it("recusa o que não é público de MEI ativo com celular", () => {
    const bad = (filters: Record<string, unknown>, extra: Record<string, unknown> = {}) =>
      expect(() => parseContactsRequest({ filters, limit: 10, ...extra })).toThrow(
        ContactsRequestError,
      );
    bad({ mei: "NO" });
    bad({ activeOnly: false });
    bad({ phone: "ANY" });
    bad({ source: "IFOOD" });
    bad({ uf: "ACRE" });
    bad({ cnae: "9" });
    bad({ city: "Rio Branco" }); // cidade sem UF
    bad({ city: "x'; drop table a;--", uf: "AC" });
    bad({}, { cursor: "abc" });
    bad({}, { cursor: "1' or '1'='1" });
  });
});

describe("adaptador contacts", () => {
  it("usa transação somente leitura, parâmetros e DDDs válidos", async () => {
    const { pool, calls, released } = fakePool([[row(1), row(2)]]);
    const adapter = createContactsAdapter({ pool, budgetMs: 5000, now: () => 0 });
    const page = await adapter.contacts({
      filters: { uf: "AC", city: "Rio Branco", cnae: "9602501" },
      limit: 2,
    });
    expect(calls[0].sql).toBe("begin read only");
    expect(calls[1].sql).toMatch(/set local statement_timeout = 5000/);
    expect(calls[2].sql).toBe(CONTACTS_SQL);
    expect(calls[2].params).toEqual([
      "",
      "01000000000000",
      "AC",
      "RIO BRANCO",
      "9602501",
      "9602501",
      3,
      VALID_DDDS,
    ]);
    expect(calls[3].sql).toBe("rollback");
    expect(released()).toBe(1);
    expect(page.rows).toHaveLength(2);
    expect(page.rows[0]).toEqual({
      cnpj: "00000000000001",
      name: "MARIA DA SILVA",
      phone: "5568998765432",
      city: "RIO BRANCO",
      uf: "AC",
      cnae: "9602501",
    });
    expect(JSON.stringify(page)).not.toContain("12345678901");
  });

  it("devolve cursor do último CNPJ quando a faixa ainda tem mais", async () => {
    const { pool } = fakePool([[row(1), row(2), row(3)]]);
    const adapter = createContactsAdapter({ pool, now: () => 0 });
    const page = await adapter.contacts({ filters: { uf: "AC" }, limit: 2 });
    expect(page.rows.map((r) => r.cnpj)).toEqual(["00000000000001", "00000000000002"]);
    expect(page.nextCursor).toBe("00000000000002");
  });

  it("encadeia faixas de CNPJ até juntar o limite e continua da faixa seguinte", async () => {
    const { pool, calls } = fakePool([[row(1)], [], [row(2_000_000_000_000)]]);
    const adapter = createContactsAdapter({ pool, now: () => 0 });
    const page = await adapter.contacts({ filters: { uf: "AC" }, limit: 2 });
    const windows = calls
      .filter((c) => c.sql === CONTACTS_SQL)
      .map((c) => [c.params?.[0], c.params?.[1]]);
    expect(windows).toEqual([
      ["", "01000000000000"],
      ["00999999999999", "02000000000000"],
      ["01999999999999", "03000000000000"],
    ]);
    expect(page.rows).toHaveLength(2);
    expect(page.nextCursor).toBe("02999999999999");
  });

  it("para no orçamento de tempo com página parcial e cursor para continuar", async () => {
    let t = 0;
    const { pool, calls } = fakePool([[], [], [], []]);
    const adapter = createContactsAdapter({ pool, budgetMs: 1000, now: () => (t += 600) });
    const page = await adapter.contacts({ filters: { uf: "AC", cnae: "9602501" }, limit: 50 });
    expect(page.rows).toEqual([]);
    expect(page.nextCursor).toMatch(/^[0-9]{8}999999$/);
    expect(calls.filter((c) => c.sql === CONTACTS_SQL).length).toBeLessThan(4);
  });

  it("retoma de um cursor de fim de faixa na faixa seguinte e termina com cursor nulo", async () => {
    const { pool, calls } = fakePool([[]]);
    const adapter = createContactsAdapter({ pool, now: () => 0 });
    const page = await adapter.contacts({
      filters: { uf: "AC" },
      limit: 5,
      cursor: "99999999999999",
    });
    expect(calls.find((c) => c.sql === CONTACTS_SQL)?.params?.slice(0, 2)).toEqual([
      "99999999999999",
      "100000000000000",
    ]);
    expect(page.nextCursor).toBeNull();
  });

  it("descarta linha sem celular válido e sempre faz rollback e release em erro", async () => {
    const { pool, calls, released } = fakePool([[row(1, { ddd1: "00" })]]);
    const adapter = createContactsAdapter({ pool, now: () => 0 });
    expect((await adapter.contacts({ filters: {}, limit: 5 })).rows).toEqual([]);

    const failing = {
      connect: async () => ({
        async query(sql: string) {
          if (sql === CONTACTS_SQL) throw new Error("boom");
          return { rows: [] };
        },
        release: () => undefined,
      }),
    };
    await expect(
      createContactsAdapter({ pool: failing }).contacts({ filters: {}, limit: 5 }),
    ).rejects.toThrow("boom");
    expect(calls.at(-1)?.sql).toBe("rollback");
    expect(released()).toBe(1);
  });
});

describe("contrato do nó e do banco", () => {
  it("o SQL é fixo, só lê e não recebe texto de quem chama", () => {
    expect(CONTACTS_SQL).not.toMatch(/\b(insert|update|delete|drop|alter|create|grant|copy)\b/i);
    expect(CONTACTS_SQL).toContain("s.opcao_mei = 'S' and s.data_exclusao_mei is null");
    expect(CONTACTS_SQL).toContain("e.situacao_cadastral = '02'");
    expect(CONTACTS_SQL).toMatch(/limit \$7/);
    expect(adapterSource).not.toMatch(/console\./);
    expect(adapterSource).toContain("begin read only");
    expect(adapterSource).toContain("default_transaction_read_only=on");
  });

  it("server.mjs liga o adaptador só em POSTGRES, passa o cursor e não loga dado", () => {
    expect(server).toContain('MODE === "POSTGRES" && isBase');
    expect(server).toContain("    cursor,\n  };");
    expect(server).toContain("LEAD_DATA_POSTGRES_ADAPTER_NOT_READY");
    expect(server).not.toMatch(/console\.(log|error|warn)\([^)]*(payload|error|rows)/);
  });

  it("o usuário de banco só lê as quatro tabelas da Receita", () => {
    expect(roleSql).toContain("nosuperuser");
    expect(roleSql).toContain("default_transaction_read_only = on");
    const grants = roleSql
      .split("\n")
      .filter((l) => /^grant select/i.test(l) || /^\s+public\.receita/.test(l));
    expect(grants.join(" ")).toMatch(
      /receita_estabelecimentos.*receita_simples.*receita_empresas.*receita_municipios/,
    );
    expect(roleSql).not.toMatch(/^grant (insert|update|delete|all)/im);
    expect(roleSql).not.toMatch(/password '[^:]/); // sem senha no git
  });
});
