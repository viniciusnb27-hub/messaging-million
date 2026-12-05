import { readFileSync } from "node:fs";
import { describe, expect, it, vi } from "vitest";
import {
  BasePanelError,
  importBaseBatch,
  loadBaseConfig,
  loadBasePanel,
  loadBaseRegions,
  parseBaseConfigRequest,
  parseBaseImportRequest,
  parseBaseRegionsRequest,
  parseBaseSaveConfigRequest,
  saveBaseConfig,
} from "@/lib/eva/lead-vault/base-panel";
import {
  BASE_IMPORT_FIELDS,
  applyMapping,
  chipErrorLabel,
  chunkRows,
  guessMapping,
  rejectedSummary,
} from "@/lib/eva/lead-vault/base-import-mapping";
import {
  EMPTY_AFFINITY_FORM,
  formToRules,
  parseTargetInput,
  rulesToForm,
} from "@/lib/eva/lead-vault/affinity-rules";

const EMPRESA = "e8285500-0000-4000-8000-000000000010";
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
    headers: { authorization: "Bearer token" },
  });

/** Simula o Supabase (auth, contexto e RPCs) e o nó privado do Cofre. */
function fakeWorld(
  options: {
    director?: boolean;
    node?: (op: string, body: Record<string, unknown>) => unknown;
  } = {},
) {
  const calls: Array<{ url: string; body: Record<string, unknown> }> = [];
  const fetchImpl = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
    const url = String(input);
    const body = init?.body ? JSON.parse(String(init.body)) : {};
    calls.push({ url, body });
    if (url.endsWith("/auth/v1/user")) return Response.json({ id: "u1" });
    if (url.endsWith("/rpc/eva_my_runtime_context"))
      return Response.json({
        userId: "u1",
        empresaId: EMPRESA,
        ownerCLevel: options.director !== false,
      });
    if (url.endsWith("/rpc/eva_base_leads_funnel"))
      return Response.json([{ origin: "ifood", band: "P1", dispatched: 5, replied: 2, bought: 1 }]);
    if (url.endsWith("/rpc/eva_base_leads_funnel_region"))
      return Response.json([{ region: "41", dispatched: 4, replied: 3, bought: 1 }]);
    if (url.includes("/api/v1/query")) {
      const data = options.node?.(String(body.operation), body);
      return Response.json({ data, externalEffects: false });
    }
    return Response.json({}, { status: 404 });
  });
  return { fetchImpl: fetchImpl as unknown as typeof fetch, calls };
}
const nodeCalls = (calls: Array<{ url: string; body: Record<string, unknown> }>) =>
  calls.filter((c) => c.url.includes("/api/v1/query")).map((c) => c.body);

describe("Base de Leads: pedidos do navegador", () => {
  it("o lote de importação aceita só as colunas conhecidas, até 200 linhas", () => {
    const parsed = parseBaseImportRequest({
      empresaId: EMPRESA,
      lote: "  Base nova  ",
      rows: [{ telefone: "41999991234", cnpj: "11111111000111", extra: "x", ifood: "sim" }],
    });
    expect(parsed).toEqual({
      empresaId: EMPRESA,
      lote: "Base nova",
      rows: [{ telefone: "41999991234", cnpj: "11111111000111", ifood: "sim" }],
    });
    expect(parseBaseImportRequest({ empresaId: EMPRESA, rows: [] })).toBeNull();
    expect(
      parseBaseImportRequest({ empresaId: EMPRESA, rows: Array.from({ length: 201 }, () => ({})) }),
    ).toBeNull();
    expect(parseBaseImportRequest({ empresaId: "x", rows: [{}] })).toBeNull();
    expect(
      parseBaseImportRequest({ empresaId: EMPRESA, rows: [{ telefone: { a: 1 } }] }),
    ).toBeNull();
    expect(parseBaseImportRequest({ empresaId: EMPRESA, rows: ["lixo"] })).toBeNull();
  });
  it("regiões, configuração e gravação só aceitam produto conhecido", () => {
    expect(
      parseBaseRegionsRequest({ empresaId: EMPRESA, product: "mobimedical", by: "ddd" }),
    ).toEqual({
      empresaId: EMPRESA,
      product: "mobimedical",
      by: "ddd",
    });
    for (const by of ["cidade", "praca", "segmento"])
      expect(
        parseBaseRegionsRequest({ empresaId: EMPRESA, product: "mobimedical", by }),
      ).toMatchObject({ by });
    expect(
      parseBaseRegionsRequest({ empresaId: EMPRESA, product: "mobimedical", by: "bairro" }),
    ).toBeNull();
    expect(parseBaseRegionsRequest({ empresaId: EMPRESA, product: "x", by: "ddd" })).toBeNull();
    expect(
      parseBaseConfigRequest({ empresaId: EMPRESA, product: "Cruzeiro_do_Sul" }),
    ).toMatchObject({ product: "cruzeiro_do_sul" });
    expect(parseBaseConfigRequest({ empresaId: EMPRESA, product: "invento" })).toBeNull();
    expect(
      parseBaseSaveConfigRequest({
        empresaId: EMPRESA,
        product: "mobimedical",
        rules: [{ type: "base", key: "base", weight: 30 }],
        targets: [{ type: "ddd", key: "41" }],
      }),
    ).toMatchObject({
      rules: [{ type: "base", key: "base", weight: 30 }],
      targets: [{ type: "ddd", uf: "", key: "41" }],
    });
    expect(
      parseBaseSaveConfigRequest({
        empresaId: EMPRESA,
        product: "mobimedical",
        rules: [{ type: "base", key: "base", weight: "x" }],
        targets: [],
      }),
    ).toBeNull();
    expect(
      parseBaseSaveConfigRequest({
        empresaId: EMPRESA,
        product: "mobimedical",
        rules: [],
        targets: Array.from({ length: 51 }, () => ({ type: "ddd", key: "41" })),
      }),
    ).toBeNull();
  });
});

describe("Base de Leads: painel", () => {
  const stats = {
    groups: [{ source: "ifood", band: "P1", total: 10, validated: 8, valid: 6, dispatched: 5 }],
    chips: [],
    job: { alive: true, lastBeatAt: null, ratePerMin: 50, waitingToCheck: 3 },
    observedAt: new Date().toISOString(),
  };
  it("sem a Base ligada devolve 'não ligada' e não chama ninguém", async () => {
    const world = fakeWorld();
    const out = await loadBasePanel(request(), EMPRESA, {
      env: {} as NodeJS.ProcessEnv,
      fetchImpl: world.fetchImpl,
    });
    expect(out).toEqual({ enabled: false, stats: null, funnel: [] });
    expect(world.calls).toHaveLength(0);
  });
  it("só a Diretoria vê: quem não é recebe 403 e o Cofre nem é consultado", async () => {
    const world = fakeWorld({ director: false, node: () => stats });
    await expect(
      loadBasePanel(request(), EMPRESA, { env, fetchImpl: world.fetchImpl }),
    ).rejects.toMatchObject({
      code: "forbidden",
      status: 403,
    });
    expect(nodeCalls(world.calls)).toHaveLength(0);
  });
  it("junta o que o Cofre sabe com o funil da Eva (responderam e compraram)", async () => {
    const world = fakeWorld({ node: () => stats });
    const out = await loadBasePanel(request(), EMPRESA, { env, fetchImpl: world.fetchImpl });
    expect(out.enabled).toBe(true);
    expect(out.stats?.groups[0].valid).toBe(6);
    expect(out.funnel).toEqual([
      { origin: "ifood", band: "P1", dispatched: 5, replied: 2, bought: 1 },
    ]);
    expect(nodeCalls(world.calls)[0]).toMatchObject({
      operation: "base.stats",
      externalEffects: false,
    });
  });
  it("Cofre fora do ar vira 503 sem vazar o motivo", async () => {
    const fetchImpl = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input);
      if (url.endsWith("/auth/v1/user")) return Response.json({ id: "u1" });
      if (url.endsWith("/rpc/eva_my_runtime_context"))
        return Response.json({ userId: "u1", empresaId: EMPRESA, ownerCLevel: true });
      throw new Error("connect ECONNREFUSED 10.0.0.5");
    });
    const error = await loadBasePanel(request(), EMPRESA, {
      env,
      fetchImpl: fetchImpl as unknown as typeof fetch,
    }).catch((e) => e);
    expect(error).toBeInstanceOf(BasePanelError);
    expect(error).toMatchObject({ code: "lead_data_unavailable", status: 503 });
    expect(String(error.message)).not.toMatch(/ECONNREFUSED|10\.0/);
  });
});

describe("Base de Leads: importação, regiões e pesos", () => {
  it("importa um lote pelo nó, só para a Diretoria, e devolve contagens", async () => {
    const world = fakeWorld({
      node: () => ({ received: 2, inserted: 1, merged: 1, rejected: { celular_invalido: 0 } }),
    });
    const input = parseBaseImportRequest({
      empresaId: EMPRESA,
      lote: "Base nova",
      rows: [{ telefone: "41999991234" }, { telefone: "41999995678" }],
    })!;
    const out = await importBaseBatch(request(), input, { env, fetchImpl: world.fetchImpl });
    expect(out).toMatchObject({ inserted: 1, merged: 1 });
    expect(nodeCalls(world.calls)[0]).toMatchObject({
      operation: "base.import",
      lote: "Base nova",
    });
    expect(JSON.stringify(out)).not.toMatch(/4199999/);
    const denied = fakeWorld({ director: false });
    await expect(
      importBaseBatch(request(), input, { env, fetchImpl: denied.fetchImpl }),
    ).rejects.toMatchObject({ status: 403 });
    expect(nodeCalls(denied.calls)).toHaveLength(0);
  });
  it("regiões: nota média e disparados do Cofre, responderam e compraram da Eva", async () => {
    const world = fakeWorld({
      node: () => ({
        product: "mobimedical",
        by: "ddd",
        rows: [
          { key: "41", contacts: 100, validated: 80, valid: 60, averageScore: 62, dispatched: 4 },
          { key: "11", contacts: 50, validated: 10, valid: 5, averageScore: 40, dispatched: 0 },
        ],
      }),
    });
    const out = await loadBaseRegions(
      request(),
      { empresaId: EMPRESA, product: "mobimedical", by: "ddd" },
      { env, fetchImpl: world.fetchImpl },
    );
    expect(out.rows[0]).toMatchObject({
      key: "41",
      averageScore: 62,
      dispatched: 4,
      replied: 3,
      bought: 1,
    });
    expect(out.rows[1]).toMatchObject({ key: "11", replied: 0, bought: 0 });
    expect(nodeCalls(world.calls)[0]).toMatchObject({
      operation: "base.regions",
      filters: { product: "mobimedical", by: "ddd" },
    });
  });
  it("lê e grava pesos e alvos pelo nó, só para a Diretoria", async () => {
    const world = fakeWorld({
      node: (op) =>
        op === "base.config"
          ? {
              product: "mobimedical",
              products: [
                {
                  key: "mobimedical",
                  name: "MobiMedical",
                  channel: "distancia",
                  active: true,
                  version: 1,
                },
              ],
              rules: [],
              targets: [],
            }
          : { saved: true, rules: 1, targets: 1 },
    });
    const cfg = await loadBaseConfig(
      request(),
      { empresaId: EMPRESA, product: "mobimedical" },
      { env, fetchImpl: world.fetchImpl },
    );
    expect(cfg.products[0].channel).toBe("distancia");
    const saved = await saveBaseConfig(
      request(),
      {
        empresaId: EMPRESA,
        product: "mobimedical",
        rules: [{ type: "base", key: "base", weight: 30 }],
        targets: [{ type: "ddd", uf: "", key: "41" }],
      },
      { env, fetchImpl: world.fetchImpl },
    );
    expect(saved).toEqual({ saved: true, rules: 1, targets: 1 });
    expect(nodeCalls(world.calls)[1]).toMatchObject({
      operation: "base.config_save",
      filters: { product: "mobimedical" },
      rules: [{ type: "base", key: "base", weight: 30 }],
    });
    const denied = fakeWorld({ director: false });
    await expect(
      saveBaseConfig(
        request(),
        { empresaId: EMPRESA, product: "mobimedical", rules: [], targets: [] },
        { env, fetchImpl: denied.fetchImpl },
      ),
    ).rejects.toMatchObject({ status: 403 });
    expect(nodeCalls(denied.calls)).toHaveLength(0);
  });
});

describe("Base de Leads: importador de planilha (navegador)", () => {
  it("sugere as colunas pelo cabeçalho", () => {
    expect(
      guessMapping([
        "Razão Social",
        "Celular",
        "CNPJ",
        "Município",
        "UF",
        "Atividade (CNAE)",
        "Tem iFood",
        "É MEI",
      ]),
    ).toEqual({
      telefone: "Celular",
      cnpj: "CNPJ",
      nome: "Razão Social",
      cidade: "Município",
      uf: "UF",
      cnae: "Atividade (CNAE)",
      ifood: "Tem iFood",
      mei: "É MEI",
    });
    expect(guessMapping(["coluna a", "coluna b"])).toEqual({});
  });
  it("aplica o mapeamento: só as colunas escolhidas, e linha sem celular fica de fora", () => {
    const out = applyMapping(
      [
        { Fone: "(41) 99999-1234", Nome: "Ana", Segredo: "não vai" },
        { Fone: "", Nome: "Sem fone" },
        { Fone: " 41988887777 ", Nome: "Beto" },
      ],
      { telefone: "Fone", nome: "Nome" },
    );
    expect(out.withoutPhone).toBe(1);
    expect(out.rows).toEqual([
      { telefone: "(41) 99999-1234", nome: "Ana" },
      { telefone: "41988887777", nome: "Beto" },
    ]);
    expect(JSON.stringify(out.rows)).not.toContain("Segredo");
    expect(applyMapping([{ a: "1" }], {}).rows).toEqual([]);
  });
  it("divide em lotes de 200 e explica os motivos em português", () => {
    expect(chunkRows(Array.from({ length: 450 }, (_, i) => i)).map((b) => b.length)).toEqual([
      200, 200, 50,
    ]);
    expect(rejectedSummary({ celular_invalido: 3, repetido_no_arquivo: 1, zero: 0 })).toBe(
      "3 celular inválido ou fixo, 1 repetidos na planilha, 0 recusados".replace(
        ", 0 recusados",
        "",
      ),
    );
    expect(chipErrorLabel("limite_429")).toMatch(/devagar/);
    expect(chipErrorLabel("http_500")).toMatch(/recusou/);
    expect(chipErrorLabel(null)).toBe("");
    expect(BASE_IMPORT_FIELDS.find((f) => f.key === "telefone")?.required).toBe(true);
  });
});

describe("Base de Leads: pesos de afinidade na tela", () => {
  it("vai das regras ao formulário e volta sem perder nada", () => {
    const rules = [
      { type: "base", key: "base", weight: 30 },
      { type: "cnae", key: "86", weight: 25 },
      { type: "cnae_b2b", key: "56", weight: 30 },
      { type: "regiao", key: "PR", weight: -5 },
      { type: "regiao_b2b", key: "41", weight: 15 },
      { type: "email", key: "b2b", weight: 10 },
      { type: "porte", key: "mei", weight: 10 },
      { type: "ifood", key: "sim", weight: 15 },
    ];
    const back = formToRules(rulesToForm(rules));
    expect(back.errors).toEqual([]);
    expect(back.rules).toEqual(expect.arrayContaining(rules));
    expect(back.rules).toHaveLength(rules.length);
  });
  it("peso vazio ou zero não vira regra; peso fora de -100 a 100 é recusado em português", () => {
    const form = {
      ...EMPTY_AFFINITY_FORM,
      base: "40",
      fixed: { "porte:mei": "0", "porte:me": "", "ifood:sim": "150" },
    };
    const out = formToRules(form);
    expect(out.rules).toEqual([{ type: "base", key: "base", weight: 40 }]);
    expect(out.errors).toEqual(["Teve iFood (CNPJ ativo na Receita): o peso vai de -100 a 100."]);
  });
  it("confere CNAE, região e repetidos", () => {
    const out = formToRules({
      ...EMPTY_AFFINITY_FORM,
      cnae: [
        { key: "8", weight: "5" },
        { key: "86", weight: "5" },
        { key: "86", weight: "7" },
      ],
      region: [
        { key: "PARANA", weight: "5" },
        { key: "41", weight: "x" },
      ],
    });
    expect(out.errors).toEqual([
      "O CNAE tem de 2 a 7 números.",
      "CNAE 86 aparece duas vezes.",
      "A região é uma UF (PR) ou um DDD (41).",
      "Região 41: o peso vai de -100 a 100.",
    ]);
    expect(formToRules({ ...EMPTY_AFFINITY_FORM, base: "150" }).errors).toEqual([
      "A nota inicial vai de 0 a 100.",
    ]);
  });
  it("alvos: DDD de 2 números ou cidade com UF", () => {
    expect(parseTargetInput("ddd", "(41)", "")).toEqual({ type: "ddd", uf: "", key: "41" });
    expect(parseTargetInput("ddd", "4", "")).toBe("O DDD tem 2 números.");
    expect(parseTargetInput("cidade", "Curitiba", "pr")).toEqual({
      type: "cidade",
      uf: "PR",
      key: "Curitiba",
    });
    expect(parseTargetInput("cidade", "Curitiba", "")).toBe(
      "Escreva a UF da cidade (por exemplo, PR).",
    );
    expect(parseTargetInput("cidade", "", "PR")).toBe("Escreva o nome da cidade.");
  });
});

describe("Base de Leads: contratos de arquivo", () => {
  const route = readFileSync("src/routes/api/lead-data/v1/base.ts", "utf8");
  const panel = readFileSync("src/components/integrations/LeadBaseValidationPanel.tsx", "utf8");
  const affinity = readFileSync("src/components/integrations/LeadBaseAffinityPanel.tsx", "utf8");
  const settings = readFileSync(
    "src/components/integrations/IntegrationSettingsPanels.tsx",
    "utf8",
  );
  const migration = readFileSync(
    "supabase/migrations/20261031140000_eva_base_leads_whatsapp_confirmado.sql",
    "utf8",
  );
  it("a rota é só POST, nunca expõe o Cofre e responde só contagens", () => {
    expect(route).toContain("POST:");
    expect(route).not.toContain("GET:");
    expect(route).not.toContain("LEAD_DATA_NODE_PRIVATE_URL");
    for (const action of [
      "stats",
      "import",
      "regions",
      "config",
      "save_config",
      "segments",
      "save_segments",
    ])
      expect(route).toContain(`"${action}"`);
  });
  it("o cartão Base de Leads mostra o painel e a afinidade", () => {
    expect(settings).toContain("<LeadBaseValidationPanel");
    expect(settings).toContain("<LeadBaseAffinityPanel");
    expect(settings).toContain("<LeadBaseSegmentsPanel");
    for (const text of [
      "Com WhatsApp",
      "Disparados",
      "Responderam",
      "Compraram",
      "Ritmo da validação",
      "Chips de checagem",
      "Última atualização da base",
    ])
      expect(panel).toContain(text);
    for (const text of [
      "Nota média",
      "Pesos da nota",
      "Atividade B2B",
      "Região B2B",
      "Alvos da fila diária",
      "Por DDD",
      "Por cidade",
    ])
      expect(affinity).toContain(text);
  });
  it("a migration fecha o núcleo e só aceita linha com WhatsApp confirmado", () => {
    expect(migration).toContain("eva_campaign_import_leads_batch_core");
    expect(migration).toContain("e.v ->> 'whatsapp_confirmado' = 'true'");
    expect(migration).toContain("'sem_whatsapp_confirmado'");
    expect(migration).toMatch(
      /revoke all on function private\.eva_campaign_import_leads_batch_core/,
    );
    expect(migration).toContain("-- SECURITY DEFINER (justificativa)");
    expect(migration).not.toMatch(/to anon/);
  });
});
