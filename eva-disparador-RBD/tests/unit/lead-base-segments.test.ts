import { readFileSync } from "node:fs";
import { describe, expect, it, vi } from "vitest";
import {
  BaseRequestError,
  DEFAULT_BONUS,
  QUEUE_SQL,
  buildPilots,
  createBaseStore,
  parseBonus,
  parseQueueRequest,
  parseSegments,
  priorityOf as nodePriorityOf,
  segmentBonus as nodeSegmentBonus,
  validSchedule as nodeValidSchedule,
} from "../../deploy/infrastructure/llm-node/lead-data-api/base-leads.mjs";
import { CONTACTS_SQL } from "../../deploy/infrastructure/llm-node/lead-data-api/postgres-adapter.mjs";
import {
  RECEITA_BY_CNPJ_SQL,
  pilotCombos,
  populatePilotPage,
} from "../../deploy/infrastructure/llm-node/lead-data-api/whatsapp-check.mjs";
import {
  DEFAULT_SEGMENT_BONUS,
  formToSegments,
  isWithinSchedule,
  priorityOf,
  segmentBonus,
  segmentForCnae,
  segmentKeyFromName,
  segmentsToForm,
  validSchedule,
} from "@/lib/eva/lead-vault/segments";
import {
  loadBaseSegments,
  parseBaseSaveSegmentsRequest,
  saveBaseSegments,
} from "@/lib/eva/lead-vault/base-panel";

const dir = "deploy/infrastructure/llm-node/lead-data-api";
const schema = readFileSync(`${dir}/create-base-schema.sql`, "utf8");
const EMPRESA = "e8285500-0000-4000-8000-000000000010";

const ORDERED = [
  {
    key: "beleza",
    name: "Beleza e estética",
    cnaes: ["9602"],
    order: 1,
    schedule: "8-10,14-16",
    active: true,
  },
  {
    key: "vendedor",
    name: "Vendedor",
    cnaes: ["7319", "4789"],
    order: 2,
    schedule: "8-20",
    active: true,
  },
  {
    key: "entregador",
    name: "Entregador",
    cnaes: ["5320", "4930", "4923", "5229"],
    order: 3,
    schedule: "9-12,14-17",
    active: true,
  },
  {
    key: "restaurantes",
    name: "Restaurantes",
    cnaes: ["5611", "5612", "5620"],
    order: 4,
    schedule: "14-17",
    active: true,
  },
  {
    key: "vestuario",
    name: "Vestuário e varejo",
    cnaes: ["4781", "47"],
    order: 5,
    schedule: "8-20",
    active: true,
  },
  {
    key: "ensino",
    name: "Ensino livre",
    cnaes: ["8599", "8593", "9313"],
    order: 6,
    schedule: "8-20",
    active: true,
  },
  {
    key: "obras",
    name: "Obras e reformas",
    cnaes: ["4399", "433", "4321", "4322"],
    order: 7,
    schedule: "8-20",
    active: true,
  },
  { key: "generico", name: "Demais", cnaes: [], order: 8, schedule: "8-20", active: true },
];

describe("ordem de segmentos aprovada pelo dono (MEI)", () => {
  it("o esquema traz os 8 segmentos na ordem: beleza, vendedor, entregador, restaurantes, vestuário, ensino, obras, genérico", () => {
    const order = [
      "'beleza', 'Beleza e estética', '{9602}', 1",
      "'vendedor', 'Vendedor e revendedor autônomo', '{7319,4789}', 2",
      "'entregador', 'Entregador, motoboy, motorista e frete', '{5320,4930,4923,5229}', 3",
      "'restaurantes', 'Restaurantes, lanchonetes e marmitas (iFood)', '{5611,5612,5620}', 4",
      "'vestuario', 'Vestuário e varejo', '{4781,47}', 5",
      "'ensino', 'Ensino livre, aulas e personal', '{8599,8593,9313}', 6",
      "'obras', 'Obras e reformas', '{4399,433,4321,4322}', 7",
      "'generico', 'Demais de alta afinidade (genérico MEI)', '{}', 8",
    ];
    let last = -1;
    for (const item of order) {
      const at = schema.indexOf(item);
      expect(at).toBeGreaterThan(last);
      last = at;
    }
  });
  it("horários: restaurantes 14h-17h; beleza cedo e à tarde; entregadores meio da manhã e da tarde; tudo entre 8h e 20h", () => {
    expect(schema).toContain(
      "'restaurantes', 'Restaurantes, lanchonetes e marmitas (iFood)', '{5611,5612,5620}', 4, '14-17'",
    );
    expect(schema).toContain("'{9602}', 1, '8-10,14-16'");
    expect(schema).toContain("'{5320,4930,4923,5229}', 3, '9-12,14-17'");
    expect(schema).toContain("check (eva_base.horarios_validos(horarios))");
  });
  it("a tabela é editável pelo dono: nome, CNAEs, ordem e horário, com versão nova a cada troca", () => {
    expect(schema).toContain("create or replace function eva_base.definir_segmentos(");
    expect(schema).toContain(
      "update eva_base.produto set versao = versao + 1 where chave = p_produto",
    );
    expect(schema).toContain("check (char_length(btrim(nome)) between 2 and 60)");
    expect(schema).toContain("check (eva_base.cnaes_validos(cnaes))");
  });
  it("a função de prioridade é única e exposta (SQL, nó e TypeScript)", () => {
    expect(schema).toContain(
      "create or replace function eva_base.prioridade(p_nota integer, p_ordem integer)",
    );
    expect(schema).toContain("create or replace function eva_base.segmento_bonus(p_ordem integer)");
    expect(schema).toContain(
      "create or replace function eva_base.segmento_de(p_produto text, p_cnae text)",
    );
    expect(schema).toContain(
      "prioridade smallint not null default 0 check (prioridade between 0 and 200)",
    );
  });
});

describe("bônus da posição e prioridade da fila", () => {
  it("máximo 20 e queda de 3 por posição, nunca abaixo de zero", () => {
    expect(DEFAULT_SEGMENT_BONUS).toEqual({ maximum: 20, step: 3 });
    expect([1, 2, 3, 4, 5, 6, 7, 8, 9].map((o) => segmentBonus(o))).toEqual([
      20, 17, 14, 11, 8, 5, 2, 0, 0,
    ]);
  });
  it("é configurável: máximo e passo", () => {
    expect(segmentBonus(1, { maximum: 10, step: 2 })).toBe(10);
    expect(segmentBonus(2, { maximum: 10, step: 2 })).toBe(8);
    expect(segmentBonus(9, { maximum: 10, step: 2 })).toBe(0);
    expect(segmentBonus(3, { maximum: 0, step: 5 })).toBe(0);
  });
  it("prioridade = nota + bônus, limitada a 200", () => {
    expect(priorityOf(80, 1)).toBe(100);
    expect(priorityOf(80, 8)).toBe(80);
    expect(priorityOf(95, 1)).toBe(115);
    expect(priorityOf(500, 1, { maximum: 100, step: 0 })).toBe(200);
    expect(priorityOf(-5, 99)).toBe(0);
  });
  it("o nó e a Eva calculam igual (um lugar só por regra)", () => {
    const bonus = { maximum: 17, step: 4 };
    for (const order of [1, 2, 3, 5, 8, 12, 99]) {
      expect(nodeSegmentBonus(order)).toBe(segmentBonus(order));
      expect(nodeSegmentBonus(order, bonus)).toBe(segmentBonus(order, bonus));
      for (const note of [0, 40, 75, 100])
        expect(nodePriorityOf(note, order, bonus)).toBe(priorityOf(note, order, bonus));
    }
    expect(DEFAULT_BONUS).toEqual(DEFAULT_SEGMENT_BONUS);
  });
  it("o segmento do contato é o de CNAE mais específico; o genérico pega o resto", () => {
    expect(segmentForCnae(ORDERED, "9602501")).toBe("beleza");
    expect(segmentForCnae(ORDERED, "4789099")).toBe("vendedor");
    expect(segmentForCnae(ORDERED, "4781400")).toBe("vestuario");
    expect(segmentForCnae(ORDERED, "4712100")).toBe("vestuario");
    expect(segmentForCnae(ORDERED, "4321500")).toBe("obras");
    expect(segmentForCnae(ORDERED, "5611203")).toBe("restaurantes");
    expect(segmentForCnae(ORDERED, "1234567")).toBe("generico");
    expect(segmentForCnae(ORDERED, null)).toBe("generico");
    expect(
      segmentForCnae(
        ORDERED.map((s) => (s.key === "generico" ? { ...s, active: false } : s)),
        "1234567",
      ),
    ).toBeNull();
  });
  it("a hora cai no horário do segmento", () => {
    expect(isWithinSchedule("14-17", 14)).toBe(true);
    expect(isWithinSchedule("14-17", 17)).toBe(false);
    expect(isWithinSchedule("8-10,14-16", 15)).toBe(true);
    expect(isWithinSchedule("8-10,14-16", 12)).toBe(false);
    expect(isWithinSchedule("lixo", 10)).toBe(false);
    for (const value of ["8-10,14-16", "9-12,14-17", "8-20"]) {
      expect(validSchedule(value)).toBe(true);
      expect(nodeValidSchedule(value)).toBe(true);
    }
    for (const value of ["7-10", "9-21", "10-9", "8-9,10-11,12-13,14-15", "8", ""]) {
      expect(validSchedule(value)).toBe(false);
      expect(nodeValidSchedule(value)).toBe(false);
    }
  });
});

describe("tabela de segmentos na tela e no nó", () => {
  it("o formulário mantém a ordem da lista e numera 1, 2, 3", () => {
    const form = segmentsToForm(ORDERED.slice().reverse());
    expect(form[0].key).toBe("beleza");
    const moved = [form[1], form[0], ...form.slice(2)];
    const out = formToSegments(moved);
    expect(out.errors).toEqual([]);
    expect(out.segments.slice(0, 2).map((s) => [s.key, s.order])).toEqual([
      ["vendedor", 1],
      ["beleza", 2],
    ]);
    expect(out.segments[0].cnaes).toEqual(["7319", "4789"]);
  });
  it("recusa nome curto, CNAE torto, horário fora de 8h-20h e segmento repetido, em português", () => {
    const base = { key: "a", name: "Ok", cnaes: "9602", schedule: "8-20", active: true };
    expect(formToSegments([base]).errors).toEqual([]);
    expect(formToSegments([{ ...base, name: "x" }]).errors[0]).toMatch(/escreva o nome/);
    expect(formToSegments([{ ...base, cnaes: "9" }]).errors[0]).toMatch(/de 2 a 7 números/);
    expect(formToSegments([{ ...base, schedule: "6-9" }]).errors[0]).toMatch(/entre 8h e 20h/);
    expect(formToSegments([base, base]).errors.join(" ")).toMatch(/repetido/);
    expect(formToSegments([]).errors).toEqual(["Deixe ao menos um segmento."]);
  });
  it("cria chave nova sem repetir", () => {
    expect(segmentKeyFromName("Pet & Cia", new Set())).toBe("pet_cia");
    expect(segmentKeyFromName("Pet & Cia", new Set(["pet_cia"]))).toBe("pet_cia_2");
    expect(segmentKeyFromName("!!", new Set())).toBe("segmento");
  });
  it("o nó valida cada segmento e o bônus de novo", () => {
    expect(
      parseSegments([
        {
          key: "beleza",
          name: "Beleza",
          cnaes: ["96-02"],
          order: 1,
          schedule: "8-10",
          active: true,
        },
      ]),
    ).toEqual([
      { chave: "beleza", nome: "Beleza", cnaes: ["9602"], ordem: 1, horarios: "8-10", ativo: true },
    ]);
    for (const bad of [
      [],
      [{ key: "A B", name: "Beleza", cnaes: [], order: 1, schedule: "8-10" }],
      [{ key: "ok", name: "x", cnaes: [], order: 1, schedule: "8-10" }],
      [{ key: "ok", name: "Beleza", cnaes: ["9"], order: 1, schedule: "8-10" }],
      [{ key: "ok", name: "Beleza", cnaes: [], order: 0, schedule: "8-10" }],
      [{ key: "ok", name: "Beleza", cnaes: [], order: 1, schedule: "6-10" }],
      [
        { key: "ok", name: "Beleza", cnaes: [], order: 1, schedule: "8-10" },
        { key: "ok", name: "Outra", cnaes: [], order: 2, schedule: "8-10" },
      ],
    ])
      expect(() => parseSegments(bad)).toThrow(BaseRequestError);
    expect(parseBonus({ maximum: 20, step: 3 })).toEqual({ maximum: 20, step: 3 });
    expect(() => parseBonus({ maximum: 101, step: 3 })).toThrow(BaseRequestError);
    expect(() => parseBonus({ maximum: 20, step: -1 })).toThrow(BaseRequestError);
    expect(() => parseBonus({ maximum: 2.5, step: 1 })).toThrow(BaseRequestError);
  });
  it("lê e grava pelo SQL fixo, e a gravação limpa o cache", async () => {
    const calls: Array<{ sql: string; params?: unknown[] }> = [];
    const client = {
      async query(sql: string, params?: unknown[]) {
        calls.push({ sql, params });
        if (sql.includes("from eva_base.segmento where produto"))
          return {
            rows: [
              {
                chave: "beleza",
                nome: "Beleza",
                cnaes: ["9602"],
                ordem: 1,
                horarios: "8-10",
                ativo: true,
              },
            ],
          };
        if (sql.includes("segmento_bonus")) return { rows: [{ valor: { maximo: 10, passo: 2 } }] };
        if (sql.includes("funil_cnae")) return { rows: [{ prefixo: "84" }, { prefixo: "9492" }] };
        return { rows: [] };
      },
      release() {},
    };
    const store = createBaseStore({
      pool: { connect: async () => client, query: client.query } as never,
    });
    const cfg = await store.getSegments("mobimedical");
    expect(cfg.segments[0]).toMatchObject({ key: "beleza", order: 1, bonus: 10, schedule: "8-10" });
    expect(cfg.bonus).toEqual({ maximum: 10, step: 2 });
    expect(cfg.publicFunnelPrefixes).toEqual(["84", "9492"]);
    const saved = await store.saveSegments({
      product: "mobimedical",
      segments: [
        {
          key: "beleza",
          name: "Beleza",
          cnaes: ["9602"],
          order: 1,
          schedule: "8-10",
          active: true,
        },
      ],
      bonus: { maximum: 10, step: 2 },
    });
    expect(saved).toEqual({ saved: true, segments: 1 });
    const call = calls.find((c) => c.sql.includes("definir_segmentos"))!;
    expect(call.params?.[0]).toBe("mobimedical");
    expect(call.params?.slice(2)).toEqual([10, 2]);
  });
});

describe("funil Público/Licitação: guardado, nunca descartado", () => {
  it("órgão público, partido e associação política têm marca própria e saem só do disparo automático", () => {
    expect(schema).toContain("check (funil in ('publico_licitacao'))");
    for (const prefix of ["'84'", "'9492'", "'9430'"])
      expect(schema).toContain(`('publico_licitacao', ${prefix})`);
    expect(QUEUE_SQL).toContain("f.funil is null");
    // Nenhuma regra apaga ficha por causa do funil.
    expect(schema).not.toMatch(/delete from eva_base\.ficha/);
  });
});

describe("fila do piloto", () => {
  it("o pedido aceita o piloto e o devolve à fila", () => {
    const req = parseQueueRequest({
      filters: { phone: "WHATSAPP_CONFIRMED", pilot: "Curitiba_Porto_Alegre" },
      limit: 5,
    });
    expect(req.pilot).toBe("curitiba_porto_alegre");
    expect(
      parseQueueRequest({ filters: { phone: "WHATSAPP_CONFIRMED" }, limit: 5 }).pilot,
    ).toBeNull();
    expect(() =>
      parseQueueRequest({ filters: { phone: "WHATSAPP_CONFIRMED", pilot: "x; drop" }, limit: 5 }),
    ).toThrow(BaseRequestError);
    expect(QUEUE_SQL).toContain(
      "left join eva_base.fila_piloto fp on fp.ficha_id = f.id and fp.piloto = $11",
    );
    expect(QUEUE_SQL).toContain("($11::text is null or fp.ficha_id is not null)");
  });
  it("cada contato da fila leva segmento, prioridade e a praça para medir separado", async () => {
    const row = {
      id: 1,
      faixa: 2,
      balde: 11,
      ordem: 1,
      nota: 90,
      prioridade: 110,
      segmento: "beleza",
      praca: "curitiba",
      cnpj: "11111111000111",
      nome: "Salão",
      telefone: "5541999991234",
      cidade: "CURITIBA",
      uf: "PR",
      cnae: "9602501",
      fonte: "receita",
    };
    const client = {
      async query(sql: string) {
        if (sql.includes("from eva_base.produto where chave"))
          return { rows: [{ canal: "distancia", ativo: true }] };
        if (sql === QUEUE_SQL) return { rows: [row] };
        return { rows: [] };
      },
      release() {},
    };
    const page = await createBaseStore({
      pool: { connect: async () => client, query: client.query } as never,
    }).queue({
      filters: { phone: "WHATSAPP_CONFIRMED", pilot: "curitiba_porto_alegre" },
      limit: 10,
    });
    expect(page.rows[0]).toMatchObject({
      segment: "beleza",
      praca: "curitiba",
      priority: 110,
      affinity: 90,
      whatsappConfirmed: true,
    });
  });
  it("o piloto padrão é Curitiba e Porto Alegre, 4 segmentos, 5 mil por segmento, nota 75 ou mais, e a fila não envia nada", () => {
    expect(schema).toContain(
      "'curitiba_porto_alegre', 'mobimedical', 'Piloto Curitiba e Porto Alegre'",
    );
    expect(schema).toContain("'{restaurantes,beleza,vendedor,entregador}', 5000, 75, true");
    expect(schema).toContain("'curitiba', 'Curitiba e região metropolitana', 'PR', '{41}'");
    expect(schema).toContain("'porto_alegre', 'Porto Alegre e região metropolitana', 'RS', '{51}'");
    for (const city of [
      "CURITIBA",
      "COLOMBO",
      "PINHAIS",
      "CANOAS",
      "GRAVATAI",
      "VIAMAO",
      "NOVO HAMBURGO",
    ])
      expect(schema).toContain(city);
    // Fila pronta, disparo desligado: nada aqui cria campanha nem fala com provedor.
    expect(schema).not.toMatch(/blast_campaigns|blast_contacts|eva_campaign_launch/);
    expect(schema).toContain("a.nota >= v_p.nota_minima");
    expect(schema).toContain("f.cnpj is not null and f.ordem is not null");
  });
  it("a checagem de WhatsApp atende o piloto primeiro", () => {
    expect(schema).toContain("order by (f.whatsapp_checado_em is not null), (f.piloto is null),");
  });
  it("todas as buscas do piloto: praça x segmento x CNAE x cidade", () => {
    const combos = pilotCombos({
      key: "p1",
      pracas: [
        { key: "curitiba", uf: "PR", cities: ["CURITIBA", "COLOMBO"] },
        { key: "porto_alegre", uf: "RS", cities: ["PORTO ALEGRE"] },
      ],
      segments: [
        { key: "beleza", cnaes: ["9602"] },
        { key: "vendedor", cnaes: ["7319", "4789"] },
      ],
    });
    expect(combos).toHaveLength((2 + 1) * 3);
    expect(combos[0]).toMatchObject({
      praca: "curitiba",
      uf: "PR",
      segment: "beleza",
      cnae: "9602",
      city: "CURITIBA",
    });
    expect(new Set(combos.map((c: { id: string }) => c.id)).size).toBe(combos.length);
  });
  it("busca uma página por vez, marca a ficha como do piloto, guarda o cursor e pára no dobro da meta", async () => {
    const state: Record<string, unknown> = {};
    const upserts: unknown[] = [];
    const marked: string[] = [];
    let groupCount = 0;
    const store = {
      getState: vi.fn(async () => ({ ...state })),
      setState: vi.fn(async (_k: string, v: Record<string, unknown>) => {
        Object.assign(state, v);
      }),
      activePilots: vi.fn(async () => [
        {
          key: "p1",
          product: "mobimedical",
          goal: 5,
          pracas: [{ key: "curitiba", uf: "PR", cities: ["CURITIBA"] }],
          segments: [{ key: "beleza", cnaes: ["9602"] }],
        },
      ]),
      pilotGroupCount: vi.fn(async () => groupCount),
      upsertFicha: vi.fn(async (f: unknown) => {
        upserts.push(f);
        return "inserida";
      }),
      updateReceita: vi.fn(async () => undefined),
      markPilot: vi.fn(async (cnpj: string) => {
        marked.push(cnpj);
      }),
    };
    const row = {
      cnpj_digits: "11111111000111",
      nome_fantasia: "Salão",
      razao_social: "",
      cnae_fiscal_principal: "9602501",
      uf: "PR",
      cidade: "CURITIBA",
      ddd1: "41",
      telefone1: "999991234",
      ddd2: "",
      telefone2: "",
    };
    let served = false;
    const client = {
      async query(sql: string) {
        if (sql === CONTACTS_SQL && !served) {
          served = true;
          return { rows: [row] };
        }
        return { rows: [] };
      },
      release() {},
    };
    const roPool = {
      connect: async () => client,
      query: vi.fn(async (sql: string) =>
        sql === RECEITA_BY_CNPJ_SQL
          ? {
              rows: [
                {
                  cnpj_digits: "11111111000111",
                  situacao_cadastral: "02",
                  porte_empresa: "01",
                  mei: true,
                  socios: 1,
                  abertura: "2022-01-01",
                },
              ],
            }
          : { rows: [] },
      ),
    };
    const out = await populatePilotPage({ store: store as never, roPool: roPool as never });
    expect(out).toMatchObject({ inserted: 1, more: true });
    expect(upserts[0]).toMatchObject({
      telefone: "5541999991234",
      fonte: "receita",
      isMei: true,
      situacaoAtiva: true,
    });
    expect(marked).toEqual(["11111111000111"]);
    expect(Object.values(state.cursors as Record<string, string>)[0]).toBe("done");
    // Mesmo grupo já no dobro da meta: não busca mais nada.
    groupCount = 10;
    const again = await populatePilotPage({ store: store as never, roPool: roPool as never });
    expect(again).toMatchObject({ inserted: 0, more: false });
  });
  it("o painel mostra, por praça e segmento, quantos já estão na fila e a meta", () => {
    const pilots = buildPilots(
      [
        {
          chave: "p1",
          nome: "Piloto",
          meta_por_segmento: 5000,
          nota_minima: 75,
          ativo: true,
          segmentos: ["beleza", "vendedor"],
          praca: "curitiba",
          praca_nome: "Curitiba e região",
        },
        {
          chave: "p1",
          nome: "Piloto",
          meta_por_segmento: 5000,
          nota_minima: 75,
          ativo: true,
          segmentos: ["beleza", "vendedor"],
          praca: "porto_alegre",
          praca_nome: "Porto Alegre e região",
        },
      ],
      [{ piloto: "p1", praca: "curitiba", segmento: "beleza", n: 4200 }],
      new Map([["beleza", "Beleza e estética"]]),
    );
    expect(pilots).toHaveLength(1);
    expect(pilots[0]).toMatchObject({ goal: 5000, minNote: 75, active: true });
    expect(pilots[0].pracas[0].segments).toEqual([
      { key: "beleza", name: "Beleza e estética", members: 4200 },
      { key: "vendedor", name: "vendedor", members: 0 },
    ]);
    expect(pilots[0].pracas[1].segments[0].members).toBe(0);
  });
});

describe("Eva: segmentos pelo servidor, só para a Diretoria", () => {
  const env = {
    LEAD_DATA_SOURCE_MODE: "NODE_PRIMARY",
    LEAD_DATA_NODE_READ_ONLY_ENABLED: "true",
    LEAD_DATA_NODE_PRIVATE_URL: "http://lead-data.internal:8088",
    LEAD_DATA_NODE_ALLOWED_HOSTS: "lead-data.internal",
    LEAD_DATA_S2S_KEY_ID: "key-1",
    LEAD_DATA_S2S_SECRET: "x".repeat(40),
    SUPABASE_URL: "https://example.supabase.co",
    SUPABASE_PUBLISHABLE_KEY: "pk",
  } as unknown as NodeJS.ProcessEnv;
  const request = () =>
    new Request("https://eva.test/api/lead-data/v1/base", {
      method: "POST",
      headers: { authorization: "Bearer t" },
    });
  const world = (director: boolean) => {
    const bodies: Array<Record<string, unknown>> = [];
    const fetchImpl = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input);
      const body = init?.body ? JSON.parse(String(init.body)) : {};
      if (url.endsWith("/auth/v1/user")) return Response.json({ id: "u1" });
      if (url.endsWith("/rpc/eva_my_runtime_context"))
        return Response.json({ userId: "u1", empresaId: EMPRESA, ownerCLevel: director });
      bodies.push(body);
      const data =
        body.operation === "base.segments"
          ? {
              product: "mobimedical",
              segments: ORDERED,
              bonus: { maximum: 20, step: 3 },
              publicFunnelPrefixes: ["84"],
            }
          : { saved: true, segments: 8 };
      return Response.json({ data, externalEffects: false });
    });
    return { fetchImpl: fetchImpl as unknown as typeof fetch, bodies };
  };
  it("pedido de gravação traz segmentos e bônus; o resto é recusado", () => {
    const good = {
      empresaId: EMPRESA,
      product: "mobimedical",
      segments: ORDERED,
      bonus: { maximum: 20, step: 3 },
    };
    expect(parseBaseSaveSegmentsRequest(good)).toMatchObject({
      product: "mobimedical",
      bonus: { maximum: 20, step: 3 },
    });
    expect(parseBaseSaveSegmentsRequest({ ...good, segments: [] })).toBeNull();
    expect(parseBaseSaveSegmentsRequest({ ...good, bonus: { maximum: "x", step: 3 } })).toBeNull();
    expect(parseBaseSaveSegmentsRequest({ ...good, product: "invento" })).toBeNull();
    expect(parseBaseSaveSegmentsRequest({ ...good, segments: [{ key: "a" }] })).toBeNull();
  });
  it("a Diretoria lê e grava; quem não é recebe 403 e o Cofre nem é consultado", async () => {
    const ok = world(true);
    const cfg = await loadBaseSegments(
      request(),
      { empresaId: EMPRESA, product: "mobimedical" },
      { env, fetchImpl: ok.fetchImpl },
    );
    expect(cfg.segments).toHaveLength(8);
    const saved = await saveBaseSegments(
      request(),
      {
        empresaId: EMPRESA,
        product: "mobimedical",
        segments: ORDERED,
        bonus: { maximum: 20, step: 3 },
      },
      { env, fetchImpl: ok.fetchImpl },
    );
    expect(saved.saved).toBe(true);
    expect(ok.bodies[1]).toMatchObject({
      operation: "base.segments_save",
      filters: { product: "mobimedical" },
      bonus: { maximum: 20, step: 3 },
    });
    const denied = world(false);
    await expect(
      loadBaseSegments(
        request(),
        { empresaId: EMPRESA, product: "mobimedical" },
        { env, fetchImpl: denied.fetchImpl },
      ),
    ).rejects.toMatchObject({ status: 403 });
    await expect(
      saveBaseSegments(
        request(),
        {
          empresaId: EMPRESA,
          product: "mobimedical",
          segments: ORDERED,
          bonus: { maximum: 20, step: 3 },
        },
        { env, fetchImpl: denied.fetchImpl },
      ),
    ).rejects.toMatchObject({ status: 403 });
    expect(denied.bodies).toHaveLength(0);
  });
});
