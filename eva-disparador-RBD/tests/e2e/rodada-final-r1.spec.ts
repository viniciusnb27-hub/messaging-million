import { expect, test, type Page } from "./network-guard";
import { RPC_FIXTURES, asDiretoria } from "./diretoria-fixture";

// Rodada final R1 (acabamentos da Diretoria) em 375px e 1440px, com dados sintéticos:
// disparos antigos viram Campanhas, Clientes aponta para Produtos, Dados da empresa mostra a
// empresa emissora, Financeiro tem o Fechamento do mês e a ficha do cliente liga o acesso.
test.use({ bypassCSP: true });

const VIEWPORTS = [
  { name: "celular", width: 375, height: 812 },
  { name: "desktop", width: 1440, height: 900 },
];

RPC_FIXTURES.eva_nfse_overview = {
  flagEnabled: false,
  settingsReady: false,
  canManage: true,
  settings: {
    cnpj_prestador: "12345678000195",
    inscricao_municipal: "98765",
    regime_tributario: "SIMPLES_NACIONAL",
    municipio_prestacao_ibge: "3550308",
    ambiente: "HOMOLOGACAO",
    serie_rps: "A",
  },
  summary: { pendente: 0, emitida: 0, erro: 0, cancelada: 0, emittedCents: 0 },
  invoices: [],
};
RPC_FIXTURES.eva_finance_command_center = {
  dre: {
    grossRevenueCents: 100000,
    netRevenueCents: 90000,
    contributionMarginCents: 50000,
    managementResultCents: 40000,
  },
  payablesPendingCents: 0,
  payablesOverdueCents: 0,
  receivablesAvailableCents: 0,
  receivablesOverdueCents: 0,
  debtBalanceCents: 0,
  units: [],
};
RPC_FIXTURES.eva_finance_month_close_report = {
  periodMonth: "2026-09-01",
  periodEnd: "2026-09-30",
  monthEnded: true,
  dre: {
    grossRevenueCents: 0,
    reversalsCents: 0,
    taxCents: 0,
    netRevenueCents: 0,
    providerFeesCents: 0,
    lsxCostCents: null,
    marginCents: 0,
    franchiseShareCents: 0,
    resultCents: 0,
  },
  counts: { payments: 0, reversals: 0, coveredLives: 0 },
  byKind: {},
  references: { lsxCostPerLifeCents: null, lsxVersion: null },
  franchise: null,
  ledgerDre: null,
  ledgerDifferenceCents: null,
  lines: [],
  closed: null,
  closeEnabled: false,
  externalEffects: false,
};

async function noOverflow(page: Page) {
  const overflow = await page.evaluate(
    () => document.documentElement.scrollWidth - document.documentElement.clientWidth,
  );
  expect(overflow, "rolagem lateral da página").toBeLessThanOrEqual(0);
}

for (const viewport of VIEWPORTS) {
  const open = async (page: Page, path: string) => {
    await page.setViewportSize({ width: viewport.width, height: viewport.height });
    await asDiretoria(page);
    await page.goto(path);
    await expect(page.locator("main").first()).toBeVisible({ timeout: 30_000 });
  };
  const only = (name: string) => name === "desktop-chromium";

  test(`R1 /blasts e /blasts/new levam a Campanhas (${viewport.name})`, async ({
    page,
  }, testInfo) => {
    test.skip(!only(testInfo.project.name), "O tamanho da tela é definido aqui, uma vez.");
    await open(page, "/blasts");
    await expect(page).toHaveURL(/\/campaigns/);
    await page.goto("/blasts/new");
    await expect(page).toHaveURL(/\/campaigns/);
  });

  test(`R1 Clientes só aponta para Produtos (${viewport.name})`, async ({ page }, testInfo) => {
    test.skip(!only(testInfo.project.name), "O tamanho da tela é definido aqui, uma vez.");
    await open(page, "/crm/clientes");
    await expect(page.getByRole("link", { name: /Produtos, MobiMedical/ })).toBeVisible({
      timeout: 15_000,
    });
    await expect(page.getByText("Importar cortesia", { exact: false })).toHaveCount(0);
    await noOverflow(page);
  });

  test(`R1 Dados da empresa mostra a empresa emissora (${viewport.name})`, async ({
    page,
  }, testInfo) => {
    test.skip(!only(testInfo.project.name), "O tamanho da tela é definido aqui, uma vez.");
    await open(page, "/empresa/dados");
    await expect(page.getByText("12.345.678/0001-95")).toBeVisible({ timeout: 15_000 });
    await expect(page.getByText("98765")).toBeVisible();
    await expect(page.getByText("Simples Nacional")).toBeVisible();
    await page.getByRole("button", { name: "Editar" }).click();
    await expect(page.getByLabel("CNPJ")).toBeVisible();
    await noOverflow(page);
  });

  test(`R1 Financeiro tem o Fechamento do mês (${viewport.name})`, async ({ page }, testInfo) => {
    test.skip(!only(testInfo.project.name), "O tamanho da tela é definido aqui, uma vez.");
    await open(page, "/financeiro");
    await expect(page.getByRole("heading", { name: "Visão financeira", exact: true })).toBeVisible({
      timeout: 30_000,
    });
    // O título "Visão financeira" também aparece na casca e no estado de carregamento; o corpo da
    // tela (e o cartão do Fechamento) só entra depois de duas leituras em sequência: o contexto da
    // empresa e o painel. Com a CPU disputada isso passa dos 10 s, então espera-se o corpo de
    // verdade (eyebrow da página) e depois o cartão, com o mesmo prazo das outras telas.
    await expect(page.getByText("Financeiro EVA", { exact: true })).toBeVisible({
      timeout: 30_000,
    });
    await expect(page.getByRole("heading", { name: "Fechamento do mês" })).toBeVisible({
      timeout: 30_000,
    });
    await noOverflow(page);
  });
}
