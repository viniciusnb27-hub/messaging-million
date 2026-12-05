import { expect, test } from "@playwright/test";
import {
  expectNoHorizontalScroll,
  isoDate,
  onlyForCelomar,
  screenshot,
  viewports,
} from "./celomar-helpers";

onlyForCelomar();

for (const vp of viewports) {
  test.describe(`locação semanal do Celomar · ${vp.name}`, () => {
    test.use({ viewport: vp.viewport, isMobile: vp.mobile, hasTouch: vp.mobile });

    test("nova locação semanal para motorista de aplicativo", async ({ page }, testInfo) => {
      await page.goto("/locacoes-veiculos");
      await page.getByRole("link", { name: "Nova locação" }).click();
      await expect(page).toHaveURL(/\/operacoes\/nova\?tipo=vehicle-rental$/);
      await expect(page.getByRole("heading", { name: "Nova locação de veículo" })).toBeVisible();

      await page.getByLabel("Ativo").selectOption({ index: 1 });
      await page
        .getByLabel("Cliente, comprador ou locatário")
        .selectOption({ label: "João Ferreira — ***.***.***-51" });
      await page.getByLabel("Valor da locação").fill("650,00");
      await page.getByLabel("Caução").fill("1.300,00");
      await expect(page.getByLabel("Frequência")).toHaveValue("WEEKLY");
      await page.getByLabel("Início", { exact: true }).fill(isoDate(1));
      await page.getByLabel("Primeiro vencimento").fill(isoDate(8));
      await page.getByLabel("Plataforma").fill("UBER");
      await page.getByLabel("Manutenção").selectOption({ label: "Proprietário" });
      await page.getByLabel("Seguro").selectOption({ label: "Motorista" });

      await expect(page.getByRole("heading", { name: "Condições de pagamento" })).toBeVisible();
      await expect(page.getByText("Locação não tem juros de parcelamento.")).toBeVisible();
      await expect(page.getByLabel("Juros do parcelamento (% a.m.)")).toHaveCount(0);
      await expect(page.getByLabel("Multa por atraso (%)")).toHaveValue("2");
      await expect(page.getByLabel("Juros de mora (% a.m.)")).toHaveValue("1");
      await expectNoHorizontalScroll(page);
      await screenshot(page, testInfo, `30-locacao-semanal-${vp.name}`);

      await page.getByRole("button", { name: "Salvar" }).click();
      await expect(page.getByText("Operação criada no modo demonstrativo.")).toBeVisible();
      await expect(page).toHaveURL(/\/locacoes-veiculos$/);
      await expect(page.getByRole("table").getByText("Semanal").first()).toBeVisible();
    });

    test("contrato da locação sai da lista e do detalhe", async ({ page }) => {
      const contractButton = page.getByRole("button", {
        name: "Gerar contrato de locação para impressão ou PDF",
      });
      const expectContractPopup = async () => {
        const popupPromise = page.waitForEvent("popup");
        await contractButton.first().click();
        const popup = await popupPromise;
        await expect(popup.locator("body")).toContainText(
          "Contrato de locação de veículo para motorista de aplicativo",
        );
        await popup.close();
      };

      await page.goto("/locacoes-veiculos");
      await expect(contractButton.first()).toBeVisible();
      await expectContractPopup();

      await page
        .getByRole("link", { name: /^Abrir locação / })
        .first()
        .click();
      await expect(page).toHaveURL(/\/locacoes-veiculos\/[^/]+$/);
      await expect(contractButton).toHaveCount(1);
      await expectNoHorizontalScroll(page);
      await expectContractPopup();
    });
  });
}
