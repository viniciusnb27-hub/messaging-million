import { readFileSync } from "node:fs";
import { describe, expect, it, vi } from "vitest";
import {
  MeiAudienceError,
  batchKeyFor,
  importMeiAudience,
  meiAudienceStatus,
  nodeFiltersFor,
  parseMeiAudienceRequest,
} from "@/lib/eva/lead-vault/campaign-audience";
import {
  MeiAudienceClientError,
  describeExclusions,
  explainMeiAudienceError,
} from "@/lib/eva/campaigns/campaign-audience-client";
import { affinityProductFor } from "@/lib/eva/lead-vault/affinity-products";

const CAMPAIGN = "e8280300-0000-4000-8000-000000000101";
const EMPRESA = "e8280300-0000-4000-8000-000000000010";
const baseEnv = {
  LEAD_DATA_SOURCE_MODE: "NODE_PRIMARY",
  LEAD_DATA_NODE_READ_ONLY_ENABLED: "true",
  LEAD_DATA_NODE_PRIVATE_URL: "http://lead-data.internal:8088",
  LEAD_DATA_NODE_ALLOWED_HOSTS: "lead-data.internal",
  LEAD_DATA_S2S_KEY_ID: "key-1",
  LEAD_DATA_S2S_SECRET: "x".repeat(40),
  SUPABASE_URL: "https://example.supabase.co",
  SUPABASE_PUBLISHABLE_KEY: "pk",
  LEAD_DATA_CAMPAIGN_AUDIENCE_ENABLED: "true",
} as unknown as NodeJS.ProcessEnv;
const request = () =>
  new Request("https://eva.test/api/lead-data/v1/campaign-audience", {
    method: "POST",
    headers: { authorization: "Bearer token" },
  });
const valid = {
  campaignId: CAMPAIGN,
  runKey: "run-abcdef12",
  quantity: 300,
  filters: { uf: "pr", city: "Curitiba", cnae: "5611-2/01" },
};
const row = (n: number) => ({
  cnpj: String(10000000000000 + n),
  name: `MEI ${n}`,
  phone: `4198800${String(1000 + n)}`,
  city: "Curitiba",
  uf: "PR",
  cnae: "5611201",
  faixa: "P2",
  fonte: "receita",
  segment: "beleza",
  praca: "curitiba",
  whatsappConfirmed: true,
});
const markOffered = () => vi.fn().mockResolvedValue({ marked: 0 });

describe("público de MEI: pedido", () => {
  it("normaliza e limita o pedido", () => {
    const parsed = parseMeiAudienceRequest(valid);
    expect(parsed?.filters).toEqual({ uf: "PR", city: "Curitiba", cnae: "5611201" });
    expect(parseMeiAudienceRequest({ ...valid, quantity: 1001 })).toBeNull();
    expect(parseMeiAudienceRequest({ ...valid, quantity: 0 })).toBeNull();
    expect(
      parseMeiAudienceRequest({ ...valid, filters: { uf: "PR", personType: "empresa" } })?.filters
        .personType,
    ).toBe("empresa");
    expect(parseMeiAudienceRequest({ ...valid, filters: { personType: "pf" } })).toBeNull();
    expect(parseMeiAudienceRequest({ ...valid, campaignId: "x" })).toBeNull();
    expect(parseMeiAudienceRequest({ ...valid, runKey: "curto" })).toBeNull();
    expect(parseMeiAudienceRequest({ ...valid, filters: { uf: "PARANA" } })).toBeNull();
  });
  it("sempre pede quem tem WhatsApp confirmado, ativo na Receita (P1 e P2)", () => {
    expect(nodeFiltersFor({ uf: "PR", city: "", cnae: "" })).toEqual({
      source: "ALL",
      activeOnly: true,
      phone: "WHATSAPP_CONFIRMED",
      uf: "PR",
    });
  });
  it("leva o produto da campanha para a fila e aceita só produto conhecido", () => {
    expect(nodeFiltersFor({ uf: "PR", city: "", cnae: "" }, "mobimedical")).toMatchObject({
      product: "mobimedical",
    });
    expect(parseMeiAudienceRequest({ ...valid, product: "mobimedical" })?.product).toBe(
      "mobimedical",
    );
    expect(parseMeiAudienceRequest({ ...valid, product: "invento" })).toBeNull();
    expect(
      nodeFiltersFor({ uf: "PR", city: "", cnae: "" }, "mobimedical", "curitiba_porto_alegre"),
    ).toMatchObject({
      pilot: "curitiba_porto_alegre",
    });
    expect(parseMeiAudienceRequest({ ...valid, pilot: "Curitiba_Porto_Alegre" })?.pilot).toBe(
      "curitiba_porto_alegre",
    );
    expect(parseMeiAudienceRequest({ ...valid, pilot: "x; drop" })).toBeNull();
    expect(affinityProductFor("MobiMedical")).toBe("mobimedical");
    expect(affinityProductFor("Cruzeiro do Sul")).toBe("cruzeiro_do_sul");
    expect(affinityProductFor("telemedicina")).toBeUndefined();
    expect(affinityProductFor(null)).toBeUndefined();
  });
  it("a chave do lote é estável e muda com a página", () => {
    const req = parseMeiAudienceRequest(valid)!;
    expect(batchKeyFor(req, null)).toBe(batchKeyFor(req, null));
    expect(batchKeyFor(req, null)).not.toBe(batchKeyFor(req, "c1"));
    expect(batchKeyFor(req, null)).toMatch(/^mei-[0-9a-f]{40}$/);
  });
});

describe("público de MEI: importação", () => {
  it("fica desligada sem a variável própria", async () => {
    const env = { ...baseEnv, LEAD_DATA_CAMPAIGN_AUDIENCE_ENABLED: "" } as NodeJS.ProcessEnv;
    expect(meiAudienceStatus(env).enabled).toBe(false);
    await expect(
      importMeiAudience(request(), parseMeiAudienceRequest(valid)!, { env }),
    ).rejects.toMatchObject({ code: "not_enabled", status: 503 });
  });

  it("busca em páginas, entrega à RPC com o token da pessoa e soma as contagens", async () => {
    const rpcCalls: Array<{ fn: string; body: Record<string, unknown>; auth: string | null }> = [];
    const fetchImpl = vi.fn(async (url: RequestInfo | URL, init?: RequestInit) => {
      const fn = String(url).split("/rpc/")[1];
      const body = JSON.parse(String(init?.body));
      rpcCalls.push({ fn, body, auth: new Headers(init?.headers).get("authorization") });
      if (fn === "eva_campaign_audience_import_guard")
        return Response.json({ empresaId: EMPRESA, total: 0, maxTotal: 5000 });
      const rows = body.p_rows as unknown[];
      return Response.json({
        inserted: rows.length - 1,
        received: rows.length,
        excluded: { opt_out: 1 },
        total: 0,
      });
    });
    const fetchContacts = vi
      .fn()
      .mockResolvedValueOnce({
        rows: Array.from({ length: 200 }, (_, i) => row(i)),
        nextCursor: "c1",
      })
      .mockResolvedValueOnce({
        rows: Array.from({ length: 100 }, (_, i) => row(300 + i)),
        nextCursor: null,
      });
    const result = await importMeiAudience(request(), parseMeiAudienceRequest(valid)!, {
      env: baseEnv,
      fetchImpl: fetchImpl as unknown as typeof fetch,
      fetchContacts,
      markOffered: markOffered(),
    });
    expect(fetchContacts.mock.calls[0][0]).toMatchObject({
      empresaId: EMPRESA,
      cursor: null,
      limit: 200,
    });
    expect(fetchContacts.mock.calls[1][0]).toMatchObject({ cursor: "c1", limit: 101 });
    expect(result).toMatchObject({ inserted: 298, received: 300, pages: 2, exhausted: true });
    expect(result.excluded).toEqual({ opt_out: 2 });
    expect(rpcCalls.every((call) => call.auth === "Bearer token")).toBe(true);
    const batches = rpcCalls.filter((call) => call.fn === "eva_campaign_import_leads_batch");
    expect(batches).toHaveLength(2);
    expect(batches[0].body.p_batch_key).not.toBe(batches[1].body.p_batch_key);
    // O servidor nunca devolve telefone ao navegador.
    expect(JSON.stringify(result)).not.toMatch(/4198800/);
  });

  it("para na quantidade pedida e respeita o teto da campanha", async () => {
    const fetchImpl = vi.fn(async (url: RequestInfo | URL, init?: RequestInit) => {
      const fn = String(url).split("/rpc/")[1];
      const body = JSON.parse(String(init?.body));
      if (fn === "eva_campaign_audience_import_guard")
        return Response.json({ empresaId: EMPRESA, total: 4990, maxTotal: 5000 });
      return Response.json({
        inserted: body.p_rows.length,
        received: body.p_rows.length,
        excluded: {},
        total: 5000,
      });
    });
    const fetchContacts = vi.fn().mockResolvedValue({
      rows: Array.from({ length: 10 }, (_, i) => row(i)),
      nextCursor: "mais",
    });
    const result = await importMeiAudience(request(), parseMeiAudienceRequest(valid)!, {
      env: baseEnv,
      fetchImpl: fetchImpl as unknown as typeof fetch,
      fetchContacts,
      markOffered: markOffered(),
    });
    expect(fetchContacts).toHaveBeenCalledTimes(1);
    expect(fetchContacts.mock.calls[0][0].limit).toBe(10);
    expect(result).toMatchObject({ inserted: 10, done: true });
  });

  it("só entra quem tem WhatsApp confirmado: o resto sai antes da RPC e vira motivo", async () => {
    const rpcBodies: Array<Record<string, unknown>> = [];
    const fetchImpl = vi.fn(async (url: RequestInfo | URL, init?: RequestInit) => {
      const fn = String(url).split("/rpc/")[1];
      const body = JSON.parse(String(init?.body));
      if (fn === "eva_campaign_audience_import_guard")
        return Response.json({ empresaId: EMPRESA, total: 0, maxTotal: 5000 });
      rpcBodies.push(body);
      return Response.json({
        inserted: body.p_rows.length,
        received: body.p_rows.length,
        excluded: {},
        total: body.p_rows.length,
      });
    });
    const mixed = [
      {
        ...row(1),
        hasIfood: true,
        nomeFantasia: "Lanches X",
        razaoSocial: "64.164.298 RICHARD DA SILVA",
        porte: "mei",
        primeiroNome: "Ana",
      },
      { ...row(2), whatsappConfirmed: false },
      { ...row(3), whatsappConfirmed: undefined },
    ];
    const fetchContacts = vi.fn().mockResolvedValue({ rows: mixed, nextCursor: null });
    const offered = markOffered();
    const result = await importMeiAudience(request(), parseMeiAudienceRequest(valid)!, {
      env: baseEnv,
      fetchImpl: fetchImpl as unknown as typeof fetch,
      fetchContacts,
      markOffered: offered,
    });
    const sent = rpcBodies[0].p_rows as Array<Record<string, unknown>>;
    expect(sent).toHaveLength(1);
    expect(sent[0]).toMatchObject({
      whatsapp_confirmado: true,
      faixa: "P2",
      fonte: "receita",
      segment: "beleza",
      praca: "curitiba",
      tem_ifood: true,
      nome_fantasia: "Lanches X",
      razao_social: "64.164.298 RICHARD DA SILVA",
      porte: "mei",
      primeiro_nome: "Ana",
    });
    expect(result.excluded.sem_whatsapp_confirmado).toBe(2);
    expect(result.received).toBe(3);
    expect(result.inserted).toBe(1);
    // O Cofre marca só quem foi entregue (não repete o mesmo contato em 90 dias).
    expect(offered.mock.calls[0][0].phones).toEqual([row(1).phone]);
  });

  it.each([
    ["Cofre vazio (checagem de WhatsApp desligada)", [] as Array<Record<string, unknown>>],
    ["só números sem confirmação", [{ ...row(2), whatsappConfirmed: false }]],
  ])("nenhum WhatsApp confirmado: avisa em vez de trazer 0 (%s)", async (_label, rows) => {
    const fetchImpl = vi.fn(async (url: RequestInfo | URL) => {
      const fn = String(url).split("/rpc/")[1];
      if (fn === "eva_campaign_audience_import_guard")
        return Response.json({ empresaId: EMPRESA, total: 0, maxTotal: 5000 });
      throw new Error(`rpc inesperada: ${fn}`);
    });
    const fetchContacts = vi.fn().mockResolvedValue({ rows, nextCursor: null });
    await expect(
      importMeiAudience(request(), parseMeiAudienceRequest(valid)!, {
        env: baseEnv,
        fetchImpl: fetchImpl as unknown as typeof fetch,
        fetchContacts,
        markOffered: markOffered(),
      }),
    ).rejects.toMatchObject({ code: "whatsapp_check_pending", status: 409 });
    // A regra não afrouxa: nada foi entregue à RPC de importação.
    expect(fetchImpl).toHaveBeenCalledTimes(1);
    expect(
      explainMeiAudienceError(new MeiAudienceClientError(409, "whatsapp_check_pending")),
    ).toContain("checagem de WhatsApp");
  });

  it("falha ao marcar no Cofre não derruba a importação", async () => {
    const fetchImpl = vi.fn(async (url: RequestInfo | URL, init?: RequestInit) => {
      const fn = String(url).split("/rpc/")[1];
      if (fn === "eva_campaign_audience_import_guard")
        return Response.json({ empresaId: EMPRESA, total: 0, maxTotal: 5000 });
      const body = JSON.parse(String(init?.body));
      return Response.json({
        inserted: body.p_rows.length,
        received: body.p_rows.length,
        excluded: {},
        total: 1,
      });
    });
    const fetchContacts = vi.fn().mockResolvedValue({ rows: [row(1)], nextCursor: null });
    const result = await importMeiAudience(request(), parseMeiAudienceRequest(valid)!, {
      env: baseEnv,
      fetchImpl: fetchImpl as unknown as typeof fetch,
      fetchContacts,
      markOffered: vi.fn().mockRejectedValue(new Error("cofre fora")),
    });
    expect(result.inserted).toBe(1);
  });

  it("quem não é Diretoria recebe 403 e nada é buscado no Cofre", async () => {
    const fetchImpl = vi.fn(async () =>
      Response.json({ message: "campaign_audience_director_required" }, { status: 400 }),
    );
    const fetchContacts = vi.fn();
    await expect(
      importMeiAudience(request(), parseMeiAudienceRequest(valid)!, {
        env: baseEnv,
        fetchImpl: fetchImpl as unknown as typeof fetch,
        fetchContacts,
        markOffered: markOffered(),
      }),
    ).rejects.toMatchObject({ code: "forbidden", status: 403 });
    expect(fetchContacts).not.toHaveBeenCalled();
  });

  it("Cofre fora do ar vira 503 sem vazar o motivo", async () => {
    const fetchImpl = vi.fn(async () =>
      Response.json({ empresaId: EMPRESA, total: 0, maxTotal: 5000 }),
    );
    const fetchContacts = vi.fn().mockRejectedValue(new Error("connect ECONNREFUSED 10.0.0.5"));
    const error = await importMeiAudience(request(), parseMeiAudienceRequest(valid)!, {
      env: baseEnv,
      fetchImpl: fetchImpl as unknown as typeof fetch,
      fetchContacts,
      markOffered: markOffered(),
    }).catch((e) => e);
    expect(error).toBeInstanceOf(MeiAudienceError);
    expect(error).toMatchObject({ code: "lead_data_unavailable", status: 503 });
    expect(String(error.message)).not.toMatch(/ECONNREFUSED|10\.0/);
  });
});

describe("público de MEI: contratos de arquivo", () => {
  const route = readFileSync("src/routes/api/lead-data/v1/campaign-audience.ts", "utf8");
  const node = readFileSync("deploy/infrastructure/llm-node/lead-data-api/server.mjs", "utf8");
  const runtime = readFileSync("src/lib/eva/lead-vault/server-runtime.ts", "utf8");
  const wizard = readFileSync("src/components/eva/campaigns/NewCampaignWizard.tsx", "utf8");
  it("a rota é só POST e nunca expõe o Cofre ao navegador", () => {
    expect(route).toContain("POST:");
    expect(route).not.toContain("GET:");
    expect(route).not.toContain("LEAD_DATA_NODE_PRIVATE_URL");
    expect(route).toContain("MeiAudienceError");
  });
  it("o nó privado aceita a operação contacts, em páginas de até 200, só com cursor nela", () => {
    expect(node).toContain('"contacts"');
    expect(node).toContain("MAX_CONTACTS_PAGE = QUEUE_PAGE_MAX");
    expect(node).toContain("!isContacts");
    expect(node).toContain("LEAD_DATA_POSTGRES_ADAPTER_NOT_READY");
  });
  it("o envio de contatos tem a própria trava, além do modo de leitura", () => {
    expect(runtime).toContain("LEAD_DATA_CAMPAIGN_AUDIENCE_ENABLED");
    expect(runtime).toContain("externalEffects: false");
  });
  it("o assistente liga o passo Público à Base de Leads sem quebrar a planilha", () => {
    expect(wizard).toContain("Base de Leads: contatos com WhatsApp confirmado");
    expect(wizard).toContain("importMeiAudience");
    expect(wizard).toContain("audience-source-");
    expect(wizard).toContain("audience-base-pilot");
    expect(wizard).toContain('pilot: "curitiba_porto_alegre"');
  });
  it("as razões de saída aparecem em português", () => {
    expect(describeExclusions({ opt_out: 2, cancelado: 1, zero: 0 })).toEqual([
      "2 pediram para não receber",
      "1 são clientes cancelados",
    ]);
  });
});

describe("checagem no envio (on_send)", () => {
  it("filtro do Cofre vira CHECK_ON_SEND com o segmento", () => {
    expect(
      nodeFiltersFor(
        { uf: "PR", city: "", cnae: "", segmento: "mei" },
        undefined,
        undefined,
        "on_send",
      ),
    ).toMatchObject({ phone: "CHECK_ON_SEND", segmento: "mei" });
    expect(nodeFiltersFor({ uf: "PR", city: "", cnae: "" }).phone).toBe("WHATSAPP_CONFIRMED");
  });
});

describe("importação com checagem no envio", () => {
  it("pede 2x, manda whatsapp_check no p_filters e não lança whatsapp_check_pending", async () => {
    const rpcCalls: Array<{ fn: string; body: Record<string, unknown> }> = [];
    const fetchImpl = vi.fn(async (url: RequestInfo | URL, init?: RequestInit) => {
      const fn = String(url).split("/rpc/")[1];
      const body = JSON.parse(String(init?.body));
      rpcCalls.push({ fn, body });
      if (fn === "eva_campaign_audience_import_guard")
        return Response.json({ empresaId: EMPRESA, total: 0, maxTotal: 5000 });
      const rows = body.p_rows as unknown[];
      return Response.json({
        inserted: rows.length,
        received: rows.length,
        excluded: {},
        total: 0,
      });
    });
    const fetchContacts = vi.fn().mockResolvedValueOnce({
      rows: Array.from({ length: 100 }, (_, i) => ({ ...row(i), whatsappConfirmed: false })),
      nextCursor: null,
    });
    const input = parseMeiAudienceRequest({
      ...valid,
      quantity: 50,
      segmento: "mei",
      whatsappCheck: "on_send",
    })!;
    expect(input.whatsappCheck).toBe("on_send");
    const result = await importMeiAudience(request(), input, {
      env: baseEnv,
      fetchImpl: fetchImpl as unknown as typeof fetch,
      fetchContacts,
      markOffered: vi.fn().mockResolvedValue(undefined),
    });
    expect(fetchContacts.mock.calls[0][0]).toMatchObject({
      limit: 100,
      filters: { phone: "CHECK_ON_SEND", segmento: "mei" },
    });
    const batch = rpcCalls.find((c) => c.fn === "eva_campaign_import_leads_batch")!;
    expect(batch.body.p_filters).toMatchObject({ whatsapp_check: "on_send" });
    expect((batch.body.p_rows as Array<Record<string, unknown>>)[0].whatsapp_confirmado).toBe(
      false,
    );
    expect(result.inserted).toBe(100);
  });

  it("on_send exige segmento", () => {
    expect(parseMeiAudienceRequest({ ...valid, whatsappCheck: "on_send" })).toBeNull();
  });
});

describe("ofertado: marcação na importação x no envio", () => {
  async function run(markOnSend: boolean) {
    const fetchImpl = vi.fn(async (url: RequestInfo | URL, init?: RequestInit) => {
      const fn = String(url).split("/rpc/")[1];
      if (fn === "eva_campaign_audience_import_guard")
        return Response.json({ empresaId: EMPRESA, total: 0, maxTotal: 5000 });
      if (fn === "eva_campaign_offered_state") return Response.json({ markOnSend });
      const rows = JSON.parse(String(init?.body)).p_rows as unknown[];
      return Response.json({
        inserted: rows.length,
        received: rows.length,
        excluded: {},
        total: 0,
      });
    });
    const offered = markOffered();
    await importMeiAudience(request(), parseMeiAudienceRequest(valid)!, {
      env: baseEnv,
      fetchImpl: fetchImpl as unknown as typeof fetch,
      fetchContacts: vi.fn().mockResolvedValue({ rows: [row(1), row(2)], nextCursor: null }),
      markOffered: offered,
    });
    return offered;
  }

  it("campanha comum (ou flag desligada) segue marcando na importação", async () => {
    expect(await run(false)).toHaveBeenCalledTimes(1);
  });

  it("campanha de lote com a flag ligada deixa a marcação para o envio", async () => {
    expect(await run(true)).not.toHaveBeenCalled();
  });
});
