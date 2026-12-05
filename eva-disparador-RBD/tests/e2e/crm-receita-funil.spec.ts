import { expect, test } from "./network-guard";
import { EMPRESA, SUPABASE, asDiretoria } from "./diretoria-fixture";

// CRM com a receita e o funil ao vivo (pedidos 32 e 33 do dono), em 375px e 1440px, com dados
// sintéticos: números no topo, totais por coluna, cartão com produto/valor/tempo/responsável,
// feed "o que mudou hoje", filtros recolhidos em "Filtrar", lista e quadro com a mesma base e a
// página sem rolagem lateral. Não certifica dado real nem autenticação real.
test.use({ bypassCSP: true });

const VIEWPORTS = [
  { name: "celular", width: 375, height: 812 },
  { name: "desktop", width: 1440, height: 900 },
];

const PIPELINE = {
  id: "pipeline-receita-e2e",
  name: "Comercial MobiMedical",
  owner_id: "dono-e2e",
  position: 0,
  created_at: new Date().toISOString(),
  empresa_id: EMPRESA.id,
  product_key: "MOBIMEDICAL",
  archived_at: null,
};

const ETAPAS = [
  ["NOVO_LEAD", "Novo lead", "VENDA", "LIVRE", "slate"],
  ["EM_CONTATO", "Em contato", "VENDA", "LIVRE", "blue"],
  ["QUALIFICADO", "Qualificado", "VENDA", "LIVRE", "blue"],
  ["PROPOSTA", "Proposta enviada", "VENDA", "LIVRE", "amber"],
  ["DEGUSTACAO", "Degustação", "VENDA", "ACAO", "mint"],
  ["AGUARDANDO_PAGAMENTO", "Aguardando pagamento", "VENDA", "AUTOMATICA", "amber"],
  ["CLIENTE_ATIVO", "Cliente ativo", "CLIENTES", "AUTOMATICA", "mint"],
  ["CORTESIA", "Cortesia", "CLIENTES", "ACAO", "mint"],
  ["EM_ATRASO", "Em atraso", "CLIENTES", "AUTOMATICA", "amber"],
  ["SUSPENSO", "Suspenso", "CLIENTES", "AUTOMATICA", "red"],
  ["CANCELADO", "Cancelado", "ENCERRADOS", "ACAO", "red"],
  ["PERDIDO", "Perdido / sem interesse", "ENCERRADOS", "LIVRE", "slate"],
] as const;

const STAGES = ETAPAS.map(([funnel_key, name, funnel_block, funnel_mode, color], position) => ({
  id: `etapa-${funnel_key.toLowerCase()}`,
  pipeline_id: PIPELINE.id,
  empresa_id: EMPRESA.id,
  name,
  position,
  color,
  funnel_key,
  funnel_block,
  funnel_mode,
}));

const lead = (n: number, stage: string, value: number | null) => ({
  id: `lead-receita-${n}`,
  empresa_id: EMPRESA.id,
  pipeline_id: PIPELINE.id,
  stage_id: `etapa-${stage}`,
  conversation_id: null,
  contact_name: `Contato sintético ${n}`,
  contact_number: null,
  primary_email: null,
  lifecycle_status: "active",
  assigned_seller_id: null,
  lead_queue_id: null,
  claimed_from_queue_id: null,
  claimed_at: null,
  value,
  notes: "",
  position: n,
  created_at: new Date(Date.now() - n * 86_400_000).toISOString(),
  updated_at: new Date().toISOString(),
  erp_sync_status: "not_sent",
  erp_last_error: null,
});

const LEADS = [
  lead(1, "novo_lead", 100),
  lead(2, "novo_lead", 50),
  lead(3, "proposta", 200),
  lead(4, "cliente_ativo", 80),
  lead(5, "cancelado", 80),
];

const RESUMO = {
  escopo: "EMPRESA",
  funil: true,
  etapas: [],
  em_negociacao: { leads: 3, valor: 350 },
  coorte: 10,
  alcancaram: { EM_CONTATO: 10, QUALIFICADO: 6, PROPOSTA: 4, CLIENTE_ATIVO: 2 },
  dias_ate_venda: 6.5,
  amostra_venda: 2,
  desde: { "lead-receita-1": new Date(Date.now() - 3 * 86_400_000).toISOString() },
  hoje: {
    total: 1,
    itens: [
      {
        lead_id: "lead-receita-3",
        nome: "Contato sintético 3",
        em: new Date().toISOString(),
        de: "Qualificado",
        para: "Proposta enviada",
        quem: "Eva",
      },
    ],
  },
};

for (const viewport of VIEWPORTS) {
  test(`CRM: receita, quadro e lista integrados em ${viewport.width}px (${viewport.name})`, async ({
    page,
  }, testInfo) => {
    test.skip(
      testInfo.project.name !== "desktop-chromium",
      "O tamanho da tela é definido aqui, uma vez.",
    );
    await page.setViewportSize({ width: viewport.width, height: viewport.height });
    const errors: string[] = [];
    page.on("pageerror", (error) => errors.push(`${error.name}: ${error.message}`));
    await asDiretoria(page);
    const buscas: string[] = [];
    // Registrada depois do asDiretoria: o Playwright tenta as rotas mais novas primeiro.
    await page.route(`${SUPABASE}/rest/v1/**`, async (route) => {
      const url = route.request().url();
      const json = (body: unknown) =>
        route.fulfill({ status: 200, contentType: "application/json", body: JSON.stringify(body) });
      if (url.includes("/rest/v1/pipelines")) return json([PIPELINE]);
      if (url.includes("/rest/v1/pipeline_stages")) return json(STAGES);
      if (url.includes("/rest/v1/pipeline_sellers")) return json([]);
      if (url.includes("/rest/v1/rpc/crm_search_leads_filtered")) {
        buscas.push(route.request().postData() ?? "");
        return json(LEADS);
      }
      if (url.includes("/rest/v1/rpc/eva_crm_funil_resumo")) return json(RESUMO);
      if (url.includes("/rest/v1/rpc/eva_funil_reconciliar")) {
        return json({ verificados: LEADS.length, movidos: 0, porEtapa: {}, proximo: null });
      }
      return route.fallback();
    });

    await page.goto("/crm");
    await expect(page.getByTestId("crm-funil-blocos")).toBeVisible({ timeout: 30_000 });

    // Topo com a receita (o ganho do mês é o mesmo do Cockpit: 47880 centavos).
    await expect(page.getByTestId("crm-kpi-negociacao")).toContainText("R$ 350,00");
    await expect(page.getByTestId("crm-kpi-ganho")).toContainText("R$ 478,80");
    await expect(page.getByTestId("crm-kpi-conversao")).toContainText("20%");
    await expect(page.getByTestId("crm-kpi-tempo")).toContainText("6,5 dias");
    await expect(page.getByTestId("crm-mudou-hoje")).toContainText("Proposta enviada");

    // Cada coluna mostra quantidade e valor; o cartão mostra produto, valor, tempo e responsável.
    await expect(
      page.getByTestId("crm-etapa-NOVO_LEAD").getByTestId("crm-totais-etapa"),
    ).toContainText("2 contatos");
    await expect(
      page.getByTestId("crm-etapa-NOVO_LEAD").getByTestId("crm-totais-etapa"),
    ).toContainText("R$ 150");
    const cartao = page.getByTestId("crm-etapa-NOVO_LEAD").getByTestId("crm-cartao").first();
    await expect(cartao).toContainText("MobiMedical");
    await expect(cartao).toContainText("Eva");
    await expect(cartao).not.toContainText("Não atribuído");

    // Filtros recolhidos: nada de bloco grande no topo; tudo atrás do botão "Filtrar".
    await expect(page.getByTestId("crm-filtros")).toHaveCount(0);
    await page.getByTestId("crm-filtrar").click();
    await expect(page.getByTestId("crm-filtros")).toBeVisible();
    await page.keyboard.press("Escape");
    await expect(page.getByTestId("crm-filtros")).toHaveCount(0);

    // Alternar para a lista não perde a busca nem a seleção.
    await page.getByLabel("Buscar").fill("sintético");
    await page
      .getByTestId("crm-etapa-NOVO_LEAD")
      .getByRole("checkbox", { name: /Selecionar Contato sintético 1/ })
      .click();
    await expect(page.getByTestId("crm-selecao")).toContainText("1 selecionado");
    await page.getByRole("radio", { name: "Lista" }).click();
    await expect(page.getByTestId("crm-lista")).toBeVisible();
    await expect(page.getByLabel("Buscar")).toHaveValue("sintético");
    await expect(page.getByTestId("crm-selecao")).toContainText("1 selecionado");
    const visivel =
      viewport.width < 768
        ? page.getByTestId("crm-lista-celular")
        : page.getByTestId("crm-lista").locator("table");
    const linhas = visivel.getByTestId("crm-linha");
    await expect(linhas).toHaveCount(5);
    // UM status por linha, sem o selo "Ativo" nem "Não atribuído".
    const primeira = linhas.first();
    await expect(primeira.getByTestId("crm-status-selo")).toHaveCount(1);
    await expect(primeira).not.toContainText(/\bAtivo\b/);
    await expect(primeira).not.toContainText("Não atribuído");
    // Voltar ao quadro mantém a seleção.
    await page.getByRole("radio", { name: "Quadro" }).click();
    await expect(page.getByTestId("crm-funil-blocos")).toBeVisible();
    await expect(page.getByTestId("crm-selecao")).toContainText("1 selecionado");

    // Celular: as colunas andam em carrossel (rolagem com encaixe), sem rolagem lateral na página.
    const overflow = await page.evaluate(
      () => document.documentElement.scrollWidth - document.documentElement.clientWidth,
    );
    expect(overflow, "rolagem lateral da página").toBeLessThanOrEqual(0);
    if (viewport.width < 768) {
      const snap = await page
        .getByTestId("crm-funil-blocos")
        .evaluate((el) => getComputedStyle(el).scrollSnapType);
      expect(snap).toContain("x");
    }
    expect(buscas.length).toBeGreaterThan(0);
    expect(errors).toEqual([]);
  });
}
