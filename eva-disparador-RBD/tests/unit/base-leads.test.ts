import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";
import {
  BaseRequestError,
  QUEUE_SQL,
  cleanBatchName,
  computeFaixa,
  createBaseStore,
  normalizeMobileBR,
  parseProduct,
  parseQueueRequest,
  parseRules,
  parseTargets,
  prepareImportRows,
} from "../../deploy/infrastructure/llm-node/lead-data-api/base-leads.mjs";

const dir = "deploy/infrastructure/llm-node/lead-data-api";
const schema = readFileSync(`${dir}/create-base-schema.sql`, "utf8");
const roleSql = readFileSync(`${dir}/create-base-role.sql`, "utf8");

type Call = { sql: string; params?: unknown[] };
function fakePool(handler: (sql: string, params?: unknown[]) => { rows: unknown[] }) {
  const calls: Call[] = [];
  const client = {
    async query(sql: string, params?: unknown[]) {
      calls.push({ sql, params });
      return handler(sql, params);
    },
    release() {},
  };
  return {
    pool: { connect: async () => client, query: client.query },
    calls,
  };
}

describe("celular brasileiro", () => {
  it("aceita os formatos de planilha e devolve 55 + DDD + 9 + 8 dígitos", () => {
    expect(normalizeMobileBR("(41) 99999-1234")).toBe("5541999991234");
    expect(normalizeMobileBR("+55 41 99999-1234")).toBe("5541999991234");
    expect(normalizeMobileBR("041999991234")).toBe("5541999991234");
    expect(normalizeMobileBR("5541999991234")).toBe("5541999991234");
  });
  it("completa o nono dígito do celular antigo e recusa fixo, sem DDD e número repetido", () => {
    expect(normalizeMobileBR("(41) 8888-7777")).toBe("5541988887777");
    expect(normalizeMobileBR("(41) 3333-4444")).toBeNull();
    expect(normalizeMobileBR("99999-1234")).toBeNull();
    expect(normalizeMobileBR("(41) 99999-9999")).toBeNull();
    expect(normalizeMobileBR("(00) 99999-1234")).toBeNull();
    expect(normalizeMobileBR("")).toBeNull();
    expect(normalizeMobileBR(null)).toBeNull();
    expect(normalizeMobileBR("1".repeat(20))).toBeNull();
  });
});

describe("faixas", () => {
  it("P2 inclui empresa ativa com WhatsApp, sem iFood", () => {
    expect(
      computeFaixa({ temIfood: false, isMei: false, whatsappAtivo: true, situacaoAtiva: true }),
    ).toBe(2);
    expect(
      computeFaixa({ temIfood: false, isMei: false, whatsappAtivo: true, situacaoAtiva: null }),
    ).toBe(3);
  });
  it("P1 é iFood com CNPJ ativo na Receita e WhatsApp validado", () => {
    expect(
      computeFaixa({ temIfood: true, isMei: false, whatsappAtivo: true, situacaoAtiva: true }),
    ).toBe(1);
  });
  it("iFood sem correspondência ativa na Receita cai para P3, mesmo com WhatsApp", () => {
    expect(
      computeFaixa({ temIfood: true, isMei: false, whatsappAtivo: true, situacaoAtiva: false }),
    ).toBe(3);
    expect(
      computeFaixa({ temIfood: true, isMei: false, whatsappAtivo: true, situacaoAtiva: null }),
    ).toBe(3);
  });
  it("P2 é MEI com WhatsApp (e não baixado na Receita); iFood ativo tem prioridade", () => {
    expect(
      computeFaixa({ temIfood: false, isMei: true, whatsappAtivo: true, situacaoAtiva: true }),
    ).toBe(2);
    expect(
      computeFaixa({ temIfood: false, isMei: true, whatsappAtivo: true, situacaoAtiva: null }),
    ).toBe(2);
    expect(
      computeFaixa({ temIfood: false, isMei: true, whatsappAtivo: true, situacaoAtiva: false }),
    ).toBe(3);
    expect(
      computeFaixa({ temIfood: true, isMei: true, whatsappAtivo: true, situacaoAtiva: true }),
    ).toBe(1);
  });
  it("sem WhatsApp confirmado, ou com opt-out, é sempre P3", () => {
    expect(
      computeFaixa({ temIfood: true, isMei: true, whatsappAtivo: null, situacaoAtiva: true }),
    ).toBe(3);
    expect(
      computeFaixa({ temIfood: true, isMei: true, whatsappAtivo: false, situacaoAtiva: true }),
    ).toBe(3);
    expect(
      computeFaixa({
        temIfood: true,
        isMei: true,
        whatsappAtivo: true,
        situacaoAtiva: true,
        optOut: true,
      }),
    ).toBe(3);
  });
  it("a coluna gerada do banco segue a mesma regra", () => {
    expect(schema).toContain("when opt_out then 3");
    expect(schema).toContain(
      "when whatsapp_ativo is true and tem_ifood and situacao_ativa is true then 1",
    );
    expect(schema).toContain("and (is_mei or situacao_ativa is true) then 2");
  });
});

describe("importador de bases novas", () => {
  it("normaliza, tira repetidos por celular e por CNPJ e conta os motivos", () => {
    const { valid, rejected } = prepareImportRows([
      {
        telefone: "(41) 99999-1234",
        cnpj: "11.111.111/0001-11",
        nome: "Ana MEI",
        uf: "pr",
        cidade: "Curitiba",
        ifood: "sim",
      },
      { telefone: "41999991234", cnpj: "22222222000122" },
      { telefone: "41988887777", cnpj: "11111111000111" },
      { telefone: "(41) 3333-4444" },
      { telefone: "41977776666", mei: "S", optout: "x" },
      "lixo",
    ] as unknown as never[]);
    expect(valid).toHaveLength(2);
    expect(valid[0]).toMatchObject({
      telefone: "5541999991234",
      cnpj: "11111111000111",
      uf: "PR",
      cidade: "CURITIBA",
      temIfood: true,
    });
    expect(valid[1]).toMatchObject({
      telefone: "5541977776666",
      cnpj: null,
      isMei: true,
      optOut: true,
    });
    expect(rejected).toEqual({ repetido_no_arquivo: 2, celular_invalido: 1, linha_invalida: 1 });
  });
  it("recusa lote com mais de 200 linhas", () => {
    expect(() => prepareImportRows(Array.from({ length: 201 }, () => ({})))).toThrow(
      BaseRequestError,
    );
  });
  it("o nome do lote é curto e sem símbolos", () => {
    expect(cleanBatchName("  Base <nova>; drop table  ")).toBe("Base nova drop table");
    expect(cleanBatchName("")).toBe("planilha");
  });
  it("grava pelo SQL fixo, sem texto de quem chama dentro do SQL", async () => {
    const { pool, calls } = fakePool(() => ({ rows: [{ r: "inserida" }] }));
    const out = await createBaseStore({ pool }).importRows(
      [{ telefone: "41999991234", cnpj: "11111111000111", nome: "x'; drop table ficha; --" }],
      { lote: "Meu lote" },
    );
    expect(out).toMatchObject({ received: 1, inserted: 1, merged: 0 });
    expect(calls[0].sql).toBe(
      "select eva_base.upsert_ficha($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11,$12,$13,$14) as r",
    );
    expect(calls[0].sql).not.toMatch(/drop table/);
    expect(calls[0].params?.[0]).toBe("5541999991234");
    // Planilha não consulta a Receita: situação desconhecida, não é dado da Receita.
    expect(calls[0].params?.slice(11)).toEqual([null, false, null]);
  });
});

describe("fila diária: só WhatsApp confirmado", () => {
  const base = { filters: { phone: "WHATSAPP_CONFIRMED" }, limit: 50 };
  it("recusa pedido sem a confirmação de WhatsApp", () => {
    expect(() => parseQueueRequest({ filters: { phone: "VALID_MOBILE" }, limit: 5 })).toThrow(
      /whatsapp_confirmation_required/,
    );
    expect(() => parseQueueRequest({ filters: {}, limit: 5 })).toThrow(
      /whatsapp_confirmation_required/,
    );
  });
  it("normaliza UF, cidade e CNAE, com produto padrão MobiMedical", () => {
    const req = parseQueueRequest({
      ...base,
      filters: { phone: "WHATSAPP_CONFIRMED", uf: "pr", city: "São José", cnae: "5611" },
    });
    expect(req).toMatchObject({
      uf: "PR",
      city: "SAO JOSE",
      cnaeLo: "5611000",
      cnaeHi: "5611999",
      product: "mobimedical",
    });
    expect(() =>
      parseQueueRequest({ ...base, filters: { phone: "WHATSAPP_CONFIRMED", city: "Curitiba" } }),
    ).toThrow(/uf_required_for_city/);
    expect(
      parseQueueRequest({ ...base, filters: { phone: "WHATSAPP_CONFIRMED", product: "FreeMobi" } })
        .product,
    ).toBe("freemobi");
    expect(() => parseProduct("x; drop")).toThrow(BaseRequestError);
  });
  it("o cursor tem quatro partes e começa antes de qualquer balde", () => {
    expect(parseQueueRequest(base).after).toEqual([0, -1000, 0, 0]);
    expect(
      parseQueueRequest({
        ...base,
        filters: { phone: "WHATSAPP_CONFIRMED", personType: "mei" },
      }).personType,
    ).toBe("mei");
    expect(() =>
      parseQueueRequest({
        ...base,
        filters: { phone: "WHATSAPP_CONFIRMED", personType: "pf" },
      }),
    ).toThrow(BaseRequestError);
    expect(parseQueueRequest({ ...base, cursor: "1.6.3.123" }).after).toEqual([1, -6, 3, 123]);
    expect(() => parseQueueRequest({ ...base, cursor: "3.1.1.1" })).toThrow(BaseRequestError);
    expect(() => parseQueueRequest({ ...base, cursor: "1.2.3" })).toThrow(BaseRequestError);
  });
  it("o SQL exige WhatsApp ativo há menos de 90 dias, fora de opt-out, P1 e P2, e sem disparo em 90 dias", () => {
    expect(QUEUE_SQL).toContain("f.whatsapp_ativo is true");
    expect(QUEUE_SQL).toContain("f.whatsapp_checado_em > now() - interval '90 days'");
    expect(QUEUE_SQL).toContain("not f.opt_out");
    expect(QUEUE_SQL).toContain("f.faixa in (1, 2)");
    expect(QUEUE_SQL).toContain("not pr.so_ifood or f.tem_ifood");
    expect(QUEUE_SQL).toContain("f.tipo_pessoa = $12");
    expect(QUEUE_SQL).toContain("f.ultimo_disparo_em < now() - interval '90 days'");
    expect(QUEUE_SQL).toContain("order by f.faixa, -(a.prioridade / 10), f.ordem, f.id");
    expect(QUEUE_SQL).toContain("f.funil is null");
    expect(QUEUE_SQL).toContain("a.nota > 0");
    expect(QUEUE_SQL).toContain(
      "join eva_base.afinidade a on a.ficha_id = f.id and a.produto = $9",
    );
    expect(QUEUE_SQL).toContain("eva_base.fila_alvo");
  });
  it("devolve só WhatsApp confirmado, com faixa, fonte e nota, e o cursor da próxima página", async () => {
    const rows = [
      {
        id: 1,
        faixa: 1,
        balde: 6,
        ordem: 1,
        nota: 65,
        cnpj: "11111111000111",
        nome: "Padaria",
        telefone: "5541999991234",
        cidade: "CURITIBA",
        uf: "PR",
        cnae: "5611203",
        fonte: "ifood",
      },
      {
        id: 2,
        faixa: 2,
        balde: 8,
        ordem: 1,
        nota: 80,
        cnpj: "22222222000122",
        nome: "Clinica",
        telefone: "5511999991234",
        cidade: "SAO PAULO",
        uf: "SP",
        cnae: "8630504",
        fonte: "receita",
      },
    ];
    const { pool, calls } = fakePool((sql) => {
      if (sql.includes("from eva_base.produto where chave"))
        return { rows: [{ canal: "distancia", ativo: true }] };
      if (sql === QUEUE_SQL) return { rows };
      return { rows: [] };
    });
    const page = await createBaseStore({ pool }).queue({ ...base, limit: 1 });
    expect(page.rows).toHaveLength(1);
    expect(page.rows[0]).toMatchObject({
      phone: "5541999991234",
      faixa: "P1",
      fonte: "ifood",
      affinity: 65,
      whatsappConfirmed: true,
    });
    expect(page.nextCursor).toBe("1.6.1.1");
    const queue = calls.find((c) => c.sql === QUEUE_SQL)!;
    expect(queue.params?.[8]).toBe("mobimedical");
    expect(queue.params?.[9]).toBe(2);
    expect(calls[0].sql).toBe("begin read only");
  });
  it("só serve produto ativo e de venda a distância (porta a porta vem depois)", async () => {
    const asProduct = (row: unknown) =>
      fakePool((sql) =>
        sql.includes("from eva_base.produto where chave")
          ? { rows: row ? [row] : [] }
          : { rows: [] },
      );
    await expect(
      createBaseStore({ pool: asProduct({ canal: "pap", ativo: true }).pool }).queue(base),
    ).rejects.toMatchObject({
      code: "product_channel_not_supported",
    });
    await expect(
      createBaseStore({ pool: asProduct({ canal: "distancia", ativo: false }).pool }).queue(base),
    ).rejects.toMatchObject({
      code: "product_not_active",
    });
    await expect(createBaseStore({ pool: asProduct(null).pool }).queue(base)).rejects.toMatchObject(
      { code: "product_not_active" },
    );
  });
});

describe("pesos de afinidade e alvos da fila", () => {
  it("valida tipo, chave e peso de cada regra", () => {
    expect(
      parseRules([
        { type: "base", key: "base", weight: 30 },
        { type: "cnae", key: "86-30", weight: 25 },
        { type: "cnae_b2b", key: "56.11", weight: 30 },
        { type: "regiao", key: "pr", weight: -5 },
        { type: "regiao_b2b", key: "rs", weight: 15 },
        { type: "email", key: "b2b", weight: 10 },
        { type: "regiao", key: "41", weight: 5 },
        { type: "porte", key: "mei", weight: 10 },
        { type: "abertura", key: "mais_10", weight: 10 },
        { type: "socios", key: "3_mais", weight: 5 },
        { type: "ifood", key: "sim", weight: 15 },
      ]),
    ).toEqual([
      { tipo: "base", chave: "base", peso: 30 },
      { tipo: "cnae", chave: "8630", peso: 25 },
      { tipo: "cnae_b2b", chave: "5611", peso: 30 },
      { tipo: "regiao", chave: "PR", peso: -5 },
      { tipo: "regiao_b2b", chave: "RS", peso: 15 },
      { tipo: "email", chave: "b2b", peso: 10 },
      { tipo: "regiao", chave: "41", peso: 5 },
      { tipo: "porte", chave: "mei", peso: 10 },
      { tipo: "abertura", chave: "mais_10", peso: 10 },
      { tipo: "socios", chave: "3_mais", peso: 5 },
      { tipo: "ifood", chave: "sim", peso: 15 },
    ]);
  });
  it("separa os pesos MEI/B2B e guarda apenas o indicador de e-mail", () => {
    expect(schema).toContain("email_valido boolean not null default false");
    expect(schema).toContain("and f.email_valido");
    expect(schema).toContain("f.is_mei then 'cnae' else 'cnae_b2b'");
    expect(schema).toContain("f.is_mei then 'abertura' else 'abertura_b2b'");
    expect(schema).toContain("f.is_mei then 'regiao' else 'regiao_b2b'");
    expect(schema).toContain("round(m.peso_maximo * 0.60)");
    expect(schema).toContain("round(m.peso_maximo * 0.25)");
  });
  it("recusa peso fora de -100 a 100, chave inválida, tipo desconhecido e repetida", () => {
    for (const bad of [
      [{ type: "base", key: "base", weight: 101 }],
      [{ type: "base", key: "base", weight: 1.5 }],
      [{ type: "cnae", key: "8", weight: 1 }],
      [{ type: "porte", key: "gigante", weight: 1 }],
      [{ type: "cor", key: "azul", weight: 1 }],
      [{ type: "regiao", key: "PARANA", weight: 1 }],
      [
        { type: "ifood", key: "sim", weight: 1 },
        { type: "ifood", key: "sim", weight: 2 },
      ],
    ])
      expect(() => parseRules(bad)).toThrow(BaseRequestError);
    expect(() =>
      parseRules(
        Array.from({ length: 201 }, (_, i) => ({ type: "cnae", key: String(1000 + i), weight: 1 })),
      ),
    ).toThrow(BaseRequestError);
  });
  it("alvos: DDD válido ou cidade com UF, no máximo 50", () => {
    expect(
      parseTargets([
        { type: "ddd", key: "41" },
        { type: "cidade", uf: "pr", key: "São José dos Pinhais" },
      ]),
    ).toEqual([
      { tipo: "ddd", uf: "", chave: "41" },
      { tipo: "cidade", uf: "PR", chave: "SAO JOSE DOS PINHAIS" },
    ]);
    for (const bad of [
      [{ type: "ddd", key: "00" }],
      [{ type: "cidade", key: "Curitiba" }],
      [{ type: "cidade", uf: "PR", key: "x" }],
      [{ type: "pais", key: "br" }],
      [
        { type: "ddd", key: "41" },
        { type: "ddd", key: "41" },
      ],
    ])
      expect(() => parseTargets(bad)).toThrow(BaseRequestError);
    expect(() =>
      parseTargets(Array.from({ length: 51 }, () => ({ type: "ddd", key: "41" }))),
    ).toThrow(BaseRequestError);
  });
  it("grava regras e alvos juntos, numa transação, e limpa o cache", async () => {
    const { pool, calls } = fakePool(() => ({ rows: [] }));
    const store = createBaseStore({ pool });
    const out = await store.saveConfig({
      product: "mobimedical",
      rules: [{ type: "base", key: "base", weight: 30 }],
      targets: [{ type: "ddd", key: "41" }],
    });
    expect(out).toEqual({ saved: true, rules: 1, targets: 1 });
    expect(calls.map((c) => c.sql.split("(")[0])).toEqual([
      "begin",
      "select eva_base.definir_regras",
      "select eva_base.definir_alvos",
      "commit",
    ]);
    expect(JSON.parse(String(calls[1].params?.[1]))).toEqual([
      { tipo: "base", chave: "base", peso: 30 },
    ]);
  });
  it("regra inválida não chega ao banco", async () => {
    const { pool, calls } = fakePool(() => ({ rows: [] }));
    await expect(
      createBaseStore({ pool }).saveConfig({
        product: "mobimedical",
        rules: [{ type: "base", key: "base", weight: 999 }],
        targets: [],
      }),
    ).rejects.toBeInstanceOf(BaseRequestError);
    expect(calls).toHaveLength(0);
  });
});

describe("painel", () => {
  it("monta por fonte e faixa, ritmo, chips e saídas, sem telefone", async () => {
    const { pool } = fakePool((sql) => {
      if (sql.includes("group by fonte, faixa"))
        return {
          rows: [{ fonte: "ifood", faixa: 1, total: 10, validados: 8, validos: 6, disparados: 2 }],
        };
      if (sql.includes("from eva_base.chip_estado"))
        return {
          rows: [
            {
              chip_id: "chk-1",
              rotulo: "Chip 1",
              estado: "ativo",
              ritmo_por_min: 50,
              teto_por_min: 120,
              pausado_ate: null,
              ultimo_erro: null,
              ultimo_erro_em: null,
              checados_hoje: 300,
              total_checados: 900,
            },
          ],
        };
      if (sql.includes("job_batimento"))
        return { rows: [{ valor: {}, atualizado_em: new Date().toISOString() }] };
      if (sql.includes("max(ifood_base_em)")) return { rows: [{ d: "2024-09-01" }] };
      if (sql.includes("saida_motivo")) return { rows: [{ saida_motivo: "opt_out", n: 3 }] };
      if (sql.includes("falhas < 3")) return { rows: [{ n: 42 }] };
      return { rows: [] };
    });
    const stats = await createBaseStore({ pool }).stats();
    expect(stats.groups).toEqual([
      { source: "ifood", band: "P1", total: 10, validated: 8, valid: 6, dispatched: 2 },
    ]);
    expect(stats.job).toMatchObject({ alive: true, ratePerMin: 50, waitingToCheck: 42 });
    expect(stats.chips[0]).toMatchObject({ id: "chk-1", state: "ativo", checkedToday: 300 });
    expect(stats.ifoodBaseDate).toBe("2024-09-01");
    expect(stats.exits).toEqual([{ reason: "opt_out", count: 3 }]);
    expect(JSON.stringify(stats)).not.toMatch(/\b55\d{11}\b/);
  });
  it("job sem batimento recente aparece como desligado, com ritmo zero", async () => {
    const { pool } = fakePool((sql) => {
      if (sql.includes("from eva_base.chip_estado"))
        return {
          rows: [
            { chip_id: "chk-1", rotulo: "", estado: "ativo", ritmo_por_min: 50, teto_por_min: 120 },
          ],
        };
      if (sql.includes("max(ifood_base_em)")) return { rows: [{ d: null }] };
      return { rows: [] };
    });
    const stats = await createBaseStore({ pool }).stats();
    expect(stats.job).toMatchObject({ alive: false, ratePerMin: 0 });
  });
});

describe("esquema do Cofre e usuário", () => {
  it("a ficha é única por telefone e por CNPJ e nasce só com celular canônico", () => {
    expect(schema).toContain(
      "create unique index if not exists ficha_telefone_key on eva_base.ficha (telefone)",
    );
    expect(schema).toContain(
      "create unique index if not exists ficha_cnpj_key on eva_base.ficha (cnpj) where cnpj is not null",
    );
    expect(schema).toContain("telefone ~ '^55[1-9][0-9]9[0-9]{8}$'");
  });
  it("nunca checa quem já foi checado em 90 dias e nunca quem a Receita deu como inativo", () => {
    expect(schema).toContain("f.whatsapp_checado_em < now() - interval '90 days'");
    expect(schema).toContain("f.situacao_ativa is not false");
    expect(schema).toContain(
      "and (whatsapp_checado_em is null or whatsapp_checado_em < now() - interval '90 days')",
    );
  });
  it("a Receita vence o iFood e o iFood é só uma marca com a data da base", () => {
    expect(schema).toContain("A Receita vence");
    expect(schema).toContain("ifood_base_em date");
    expect(schema).toContain("p_dados_receita");
  });
  it("tem produtos com canal de venda, regras com limites e alvos da fila", () => {
    expect(schema).toContain(
      "canal text not null default 'distancia' check (canal in ('distancia', 'pap'))",
    );
    for (const product of ["mobimedical", "freemobi", "mobipedidos", "cruzeiro_do_sul"])
      expect(schema).toContain(`'${product}'`);
    expect(schema).toContain("peso integer not null check (peso between -100 and 100)");
    expect(schema).toContain("create table if not exists eva_base.fila_alvo");
    expect(schema).toContain("least(coalesce(p_limite, 500), 2000)");
  });
  it("entra e sai da lista: opt-out, baixa na Receita e número sem WhatsApp", () => {
    expect(schema).toContain("when opt_out then 'opt_out'");
    expect(schema).toContain("when situacao_ativa is false then 'baixa_receita'");
    expect(schema).toContain("when whatsapp_ativo is false then 'numero_invalido'");
  });
  it("o usuário de escrita só mexe no esquema da base e não apaga fichas", () => {
    expect(roleSql).toContain(
      "grant select, insert, update on all tables in schema eva_base to lead_base_rw",
    );
    expect(roleSql).not.toMatch(/grant[^;]*delete[^;]*eva_base\.ficha/);
    expect(roleSql).toContain("nosuperuser");
    expect(roleSql).not.toMatch(/password '/);
  });
});

describe("fila CHECK_ON_SEND", () => {
  it("só aceita com segmento e marca onSend; sem segmento é recusado", async () => {
    const { parseQueueRequest } =
      await import("../../deploy/infrastructure/llm-node/lead-data-api/base-leads.mjs");
    const ok = parseQueueRequest({
      filters: { phone: "check_on_send", segmento: "mei" },
      limit: 10,
    });
    expect(ok.onSend).toBe(true);
    expect(() => parseQueueRequest({ filters: { phone: "CHECK_ON_SEND" }, limit: 10 })).toThrow();
    expect(parseQueueRequest({ filters: { phone: "WHATSAPP_CONFIRMED" }, limit: 10 }).onSend).toBe(
      false,
    );
  });
});
