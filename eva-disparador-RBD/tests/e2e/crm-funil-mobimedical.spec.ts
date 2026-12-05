import { expect, test } from "./network-guard";
import { EMPRESA, SUPABASE, asDiretoria } from "./diretoria-fixture";

// Quadro do CRM com o funil único da MobiMedical (20261026910000), em 375px e 1440px, com dados
// sintéticos: 3 blocos, 12 etapas, cadeado nas etapas que só o pagamento muda e a página sem
// rolagem lateral (o quadro rola dentro dele). Não certifica dado real nem autenticação real.
test.use({ bypassCSP: true });

const VIEWPORTS = [
  { name: "celular", width: 375, height: 812 },
  { name: "desktop", width: 1440, height: 900 },
];

const PIPELINE = {
  id: "pipeline-funil-e2e",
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

const lead = (n: number, stage: string) => ({
  id: `lead-funil-${n}`,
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
  value: null,
  notes: "",
  position: n,
  created_at: new Date(Date.now() - n * 60_000).toISOString(),
  updated_at: new Date().toISOString(),
  erp_sync_status: "not_sent",
  erp_last_error: null,
});

const LEADS = [
  lead(1, "novo_lead"),
  lead(2, "novo_lead"),
  lead(3, "degustacao"),
  lead(4, "cliente_ativo"),
  lead(5, "cortesia"),
  lead(6, "perdido"),
];

for (const viewport of VIEWPORTS) {
  test(`CRM: funil MobiMedical em 3 blocos cabe em ${viewport.width}px (${viewport.name})`, async ({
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
    const reconciliar: string[] = [];
    // Registrada depois do asDiretoria: o Playwright tenta as rotas mais novas primeiro.
    await page.route(`${SUPABASE}/rest/v1/**`, async (route) => {
      const url = route.request().url();
      const json = (body: unknown) =>
        route.fulfill({ status: 200, contentType: "application/json", body: JSON.stringify(body) });
      if (url.includes("/rest/v1/pipelines")) return json([PIPELINE]);
      if (url.includes("/rest/v1/pipeline_stages")) return json(STAGES);
      if (url.includes("/rest/v1/pipeline_sellers")) return json([]);
      if (url.includes("/rest/v1/rpc/crm_search_leads_filtered")) return json(LEADS);
      if (url.includes("/rest/v1/rpc/eva_funil_reconciliar")) {
        reconciliar.push(route.request().postData() ?? "");
        return json({ verificados: LEADS.length, movidos: 0, porEtapa: {}, proximo: null });
      }
      return route.fallback();
    });

    await page.goto("/crm");
    const board = page.getByTestId("crm-funil-blocos");
    await expect(board).toBeVisible({ timeout: 30_000 });

    for (const block of ["VENDA", "CLIENTES", "ENCERRADOS"]) {
      await expect(page.getByTestId(`crm-bloco-${block}`)).toHaveCount(1);
    }
    await expect(page.getByTestId("crm-bloco-VENDA").locator("h3")).toHaveText(/Venda/i);
    await expect(page.getByTestId("crm-bloco-CLIENTES").locator("h3")).toHaveText(/Clientes/i);
    await expect(page.getByTestId("crm-bloco-ENCERRADOS").locator("h3")).toHaveText(/Encerrados/i);
    await expect(
      board.locator('[data-testid^="crm-etapa-"]:not([data-testid="crm-etapa-cadeado"])'),
    ).toHaveCount(12);
    for (const [key, name] of ETAPAS) {
      await expect(page.getByTestId(`crm-etapa-${key}`).locator("h2")).toHaveText(name);
    }

    // Cadeado com a explicação só nas 4 etapas do pagamento.
    await expect(board.getByTestId("crm-etapa-cadeado")).toHaveCount(4);
    for (const key of ["AGUARDANDO_PAGAMENTO", "CLIENTE_ATIVO", "EM_ATRASO", "SUSPENSO"]) {
      await expect(
        page.getByTestId(`crm-etapa-${key}`).getByTestId("crm-etapa-cadeado"),
      ).toHaveText("Muda sozinha pelo pagamento");
      await expect(
        page.getByTestId(`crm-etapa-${key}`).getByLabel("Muda sozinha pelo pagamento"),
      ).toHaveCount(1);
    }
    for (const key of ["NOVO_LEAD", "DEGUSTACAO", "CORTESIA", "CANCELADO", "PERDIDO"]) {
      await expect(
        page.getByTestId(`crm-etapa-${key}`).getByTestId("crm-etapa-cadeado"),
      ).toHaveCount(0);
    }

    // Cada lead aparece na etapa do status.
    await expect(
      page.getByTestId("crm-etapa-NOVO_LEAD").getByText(/Contato sintético/),
    ).toHaveCount(2);
    await expect(
      page.getByTestId("crm-etapa-CLIENTE_ATIVO").getByText("Contato sintético 4"),
    ).toBeVisible();
    await expect(
      page.getByTestId("crm-etapa-CORTESIA").getByText("Contato sintético 5"),
    ).toBeVisible();

    // Ao abrir, o quadro pede uma reconciliação (uma vez) para a empresa do funil.
    await expect.poll(() => reconciliar.length).toBe(1);
    expect(reconciliar[0]).toContain(EMPRESA.id);

    const overflow = await page.evaluate(
      () => document.documentElement.scrollWidth - document.documentElement.clientWidth,
    );
    expect(overflow, "rolagem lateral da página").toBeLessThanOrEqual(0);
    const boardScrolls = await board.evaluate((el) => getComputedStyle(el).overflowX);
    expect(["auto", "scroll"]).toContain(boardScrolls);
    expect(errors).toEqual([]);
  });
}
