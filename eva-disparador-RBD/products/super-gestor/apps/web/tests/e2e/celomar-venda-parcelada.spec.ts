import { expect, test, type Page } from "@playwright/test";
import {
  expectNoHorizontalScroll,
  isoDate,
  onlyForCelomar,
  screenshot,
  viewports,
} from "./celomar-helpers";

onlyForCelomar();

/** Valor em reais; aceita o espaço inseparável que o Intl usa depois de "R$". */
const MONEY = (value: string) => new RegExp("R\\$\\s" + value.replace(/\./g, "\\."));

async function openNewSale(page: Page) {
  await page.goto("/vendas-veiculos");
  await page.getByRole("link", { name: "Nova venda" }).click();
  await expect(page).toHaveURL(/\/operacoes\/nova\?tipo=vehicle-sale$/);
  await expect(page.getByRole("heading", { name: "Nova venda de veículo" })).toBeVisible();
}

for (const vp of viewports) {
  test.describe(`venda parcelada do Celomar · ${vp.name}`, () => {
    test.use({ viewport: vp.viewport, isMobile: vp.mobile, hasTouch: vp.mobile });

    test("venda de R$ 58.000 com R$ 10.000 de entrada em 24x a 1,99% a.m. mostra parcela de R$ 2.534,94", async ({
      page,
    }, testInfo) => {
      await openNewSale(page);
      await page.getByLabel("Ativo").selectOption({ index: 1 });
      await page.getByLabel("Cliente, comprador ou locatário").selectOption({ index: 1 });
      await page.getByLabel("Preço da venda").fill("58.000,00");
      await expect(page.getByLabel("Forma de pagamento")).toHaveValue("INSTALLMENT");
      await page.getByLabel("Entrada").fill("10.000,00");
      await page.getByLabel("Número de parcelas").fill("24");
      await page.getByLabel("Data da primeira parcela").fill(isoDate(30));
      await page.getByLabel("Juros do parcelamento (% a.m.)").fill("1,99");

      const preview = page.getByRole("region", { name: "Prévia das parcelas" });
      await expect(preview).toBeVisible();
      await expect(page.getByTestId("preview-principal")).toContainText(MONEY("48.000,00"));
      await expect(page.getByTestId("preview-installment")).toContainText(MONEY("2.534,94"));
      await expect(page.getByTestId("preview-installment")).toContainText(/24x de R\$\s2\.534,94/);
      await expect(page.getByTestId("preview-total-interest")).toContainText("Tabela Price");
      const rows = preview.locator("tbody tr");
      await expect(rows).toHaveCount(24);
      await expect(rows.first()).toContainText("1/24");
      await expect(rows.last()).toContainText("24/24");
      await expect(rows.last().locator("td").last()).toHaveText(/R\$\s0,00/);
      await expectNoHorizontalScroll(page);
      await screenshot(page, testInfo, `20-venda-parcelada-previa-${vp.name}`);

      await page.getByRole("button", { name: "Salvar" }).click();
      await expect(page.getByText("Operação criada no modo demonstrativo.")).toBeVisible();
      await expect(page).toHaveURL(/\/vendas-veiculos$/);
      // O modo demonstração guarda a venda em memória: ela aparece na lista.
      await expect(page.getByText("VDA-000152").first()).toBeVisible();
    });

    test("prévia no celular não quebra valores e mostra juros e saldo no detalhe", async ({
      page,
    }) => {
      await openNewSale(page);
      await page.getByLabel("Preço da venda").fill("58.000,00");
      await page.getByLabel("Entrada").fill("10.000,00");
      await page.getByLabel("Data da primeira parcela").fill(isoDate(30));
      const preview = page.getByRole("region", { name: "Prévia das parcelas" });
      const amount = preview.locator("tbody tr").first().locator("td").nth(3);
      await expect(amount).toHaveText(MONEY("2.534,94"));
      // "R$" e o número ficam na mesma linha (o texto ocupa uma linha só).
      const textLines = await amount.evaluate((cell) => {
        const range = document.createRange();
        range.selectNodeContents(cell);
        return new Set([...range.getClientRects()].map((rect) => Math.round(rect.top))).size;
      });
      expect(textLines, "R$ e o valor ficam na mesma linha").toBe(1);
      const balance = preview.locator("tbody tr").first().locator("td").last();
      if (vp.mobile) {
        await expect(balance).toBeHidden();
        await preview
          .getByRole("button", { name: /Ver juros, amortização e saldo da parcela 1\/24/ })
          .click();
      }
      await expect(balance).toBeVisible();
      await expect(balance).toHaveText(/R\$\s46\./);
      await expectNoHorizontalScroll(page);
    });

    test("venda pré-preenche os juros sugeridos do Celomar (1,99% a.m., multa 2%, mora 1%)", async ({
      page,
    }) => {
      await openNewSale(page);
      await expect(page.getByLabel("Multa por atraso (%)")).toHaveValue("2");
      await expect(page.getByLabel("Juros de mora (% a.m.)")).toHaveValue("1");
      await expect(page.getByLabel("Juros do parcelamento (% a.m.)")).toHaveValue(/^1,99$/);
      // É só sugestão: o operador pode trocar.
      await page.getByLabel("Juros do parcelamento (% a.m.)").fill("0");
      await expect(page.getByLabel("Juros do parcelamento (% a.m.)")).toHaveValue("0");
    });

    test("botão Vender do estoque abre a venda com o veículo e o preço anunciado", async ({
      page,
    }) => {
      await page.goto("/estoque?veiculo=demo-vehicle-01");
      await page.getByRole("link", { name: "Vender" }).click();
      await expect(page).toHaveURL(/\/operacoes\/nova\?tipo=vehicle-sale&assetId=demo-vehicle-01$/);
      await expect(page.getByRole("heading", { name: "Nova venda de veículo" })).toBeVisible();
      await expect(page.getByLabel("Ativo")).toHaveValue("demo-vehicle-01");
      await expect(page.getByLabel("Preço da venda")).toHaveValue("74.900,00");
      await expect(page.getByLabel("Juros do parcelamento (% a.m.)")).toHaveValue("1,99");
    });
  });
}

test("venda só oferece veículos disponíveis (nem vendidos nem locados)", async ({ page }) => {
  await openNewSale(page);
  const options = await page.getByLabel("Ativo").locator("option").allInnerTexts();
  expect(options.filter((option) => option !== "Selecione").length).toBeGreaterThan(0);
  // VEI-000151 (Onix) está VENDIDO e VEI-000181 (Kwid) está LOCADO na base demo.
  expect(options.join(" | ")).not.toMatch(/VEI-000151|VEI-000181/);
});

test("locação também só oferece veículos disponíveis", async ({ page }) => {
  await page.goto("/operacoes/nova?tipo=vehicle-rental");
  const options = await page.getByLabel("Ativo").locator("option").allInnerTexts();
  expect(options.filter((option) => option !== "Selecione").length).toBeGreaterThan(0);
  // Vendido, locado, reservado (VEI-000203) e em manutenção (VEI-000206) ficam de fora.
  expect(options.join(" | ")).not.toMatch(/VEI-000151|VEI-000181|VEI-000203|VEI-000206|VEI-000208/);
});

test("veículo vendido na sessão sai da lista de disponíveis", async ({ page }) => {
  await page.goto("/operacoes/nova?tipo=vehicle-sale&assetId=demo-vehicle-02");
  await expect(page.getByLabel("Ativo")).toHaveValue("demo-vehicle-02");
  await page.getByLabel("Cliente, comprador ou locatário").selectOption({ index: 1 });
  await page.getByLabel("Data da primeira parcela").fill(isoDate(30));
  await expect(page.getByLabel("Preço da venda")).toHaveValue("62.900,00");
  await page.getByRole("button", { name: "Salvar" }).click();
  await expect(page).toHaveURL(/\/vendas-veiculos$/);
  await expect(page.getByText("Hyundai HB20 Comfort 1.0").first()).toBeVisible();
  await page.getByRole("link", { name: "Nova venda" }).click();
  const options = await page.getByLabel("Ativo").locator("option").allInnerTexts();
  expect(options.join(" | ")).not.toMatch(/VEI-000202/);
});
