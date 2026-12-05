import { expect, test } from "./network-guard";
import { RPC_FIXTURES, asDiretoria } from "./diretoria-fixture";

// Conciliação de hora em hora: o alerta aparece em "Precisa de atenção" do dashboard, o clique
// leva à lista de divergências no Financeiro e o menu Financeiro mostra o selo. Celular (375px)
// e desktop (1440px), com dados sintéticos.
test.use({ bypassCSP: true });

// A lista de divergências abre dentro da visão financeira, que precisa do centro de comando
// e do cartão de fechamento do mês.
RPC_FIXTURES.eva_finance_month_close_report = {
  periodMonth: "2026-09-01",
  periodEnd: "2026-09-30",
  monthEnded: true,
  dre: {
    grossRevenueCents: 100000,
    reversalsCents: 0,
    taxCents: 15500,
    netRevenueCents: 84500,
    providerFeesCents: 2000,
    lsxCostCents: 10000,
    marginCents: 72500,
    franchiseShareCents: 5000,
    resultCents: 67500,
  },
  counts: { payments: 20, reversals: 0, coveredLives: 20 },
  byKind: {},
  references: { lsxCostPerLifeCents: 690, lsxVersion: "v1" },
  franchise: null,
  ledgerDre: null,
  ledgerDifferenceCents: null,
  lines: [],
  closed: null,
  closeEnabled: false,
  externalEffects: false,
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

const VIEWPORTS = [
  { name: "celular", width: 375, height: 812 },
  { name: "desktop", width: 1440, height: 900 },
];

for (const viewport of VIEWPORTS) {
  test.describe(`Conciliação de hora em hora em ${viewport.width}px (${viewport.name})`, () => {
    test.beforeEach(async ({ page }, testInfo) => {
      test.skip(
        testInfo.project.name !== "desktop-chromium",
        "O tamanho da tela é definido aqui, uma vez.",
      );
      await page.setViewportSize({ width: viewport.width, height: viewport.height });
      await asDiretoria(page);
    });

    test("o alerta do dashboard leva à lista de divergências do Financeiro", async ({ page }) => {
      const errors: string[] = [];
      page.on("pageerror", (error) => errors.push(error.message));

      await page.goto("/dashboard");
      await expect(page.getByText("Precisa de atenção")).toBeVisible({ timeout: 30_000 });
      const alerta = page.getByRole("link", {
        name: /2 divergências na conciliação do financeiro/,
      });
      await expect(alerta).toBeVisible();
      await expect(alerta).toContainText("Ver divergências");

      await alerta.click();
      await expect(page).toHaveURL(/\/financeiro\?divergencias=1/);
      const lista = page.getByTestId("conciliacao-divergencias");
      await expect(lista).toBeVisible({ timeout: 30_000 });
      await expect(lista).toContainText("Divergências da conciliação");
      await expect(lista).toContainText("Pago no Asaas, mas a parcela continua em aberto", {
        timeout: 30_000,
      });
      await expect(lista).toContainText("Sincronização com a LSX sem resposta");
      await expect(lista).toContainText("2 alertas abertos");
      await expect(lista).toContainText("3 casos");
      await expect(lista).not.toContainText("O que esta tela mostra");

      const overflow = await page.evaluate(
        () => document.documentElement.scrollWidth - document.documentElement.clientWidth,
      );
      expect(overflow, "rolagem lateral da página").toBeLessThanOrEqual(0);
      expect(errors).toEqual([]);
    });

    if (viewport.width >= 1024) {
      test("o menu Financeiro mostra o selo com as divergências abertas", async ({ page }) => {
        await page.goto("/dashboard");
        const selo = page.getByTestId("selo-financeiro-divergencias").first();
        await expect(selo).toBeVisible({ timeout: 30_000 });
        await expect(selo).toHaveText("2");
      });
    }
  });
}
