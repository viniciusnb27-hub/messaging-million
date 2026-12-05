import { expect, test, type Page } from "@playwright/test";
import { expectNoHorizontalScroll, onlyForCelomar, screenshot, viewports } from "./celomar-helpers";

onlyForCelomar();

/** Venda parcelada (CEL-VD) e locação semanal (CEL-LC) fictícias do tenant de veículos. */
const SALE = /Selecionar parcela .*contrato CEL-VD/;
const RENTAL = /Selecionar parcela .*contrato CEL-LC/;

async function openReceivables(page: Page) {
  await page.getByLabel("CPF ou CNPJ").fill("52998224725");
  await page.getByRole("button", { name: /Receber código/ }).click();
  await expect(page.getByRole("heading", { name: "Digite o código" })).toBeVisible();
  await page.getByLabel("Código de segurança").fill("123456");
  await page.getByRole("button", { name: "Acessar parcelas" }).click();
  await expect(page.getByRole("heading", { name: "Escolha uma parcela" })).toBeVisible();
}

/** Nada (aviso, toast) pode ficar por cima do nome do parceiro no cabeçalho. */
async function expectHeaderUncovered(page: Page) {
  await expect(page.locator(".sc-header strong")).toBeVisible();
  await expect
    .poll(
      () =>
        page.evaluate(() => {
          window.scrollTo(0, 0);
          const brand = document.querySelector(".sc-header strong");
          if (!brand) return "sem cabeçalho";
          const rect = brand.getBoundingClientRect();
          const element = document.elementFromPoint(
            rect.left + rect.width / 2,
            rect.top + rect.height / 2,
          );
          return element?.closest(".sc-header") ? "livre" : (element?.className ?? "fora da tela");
        }),
      { message: "o cabeçalho não pode ficar coberto" },
    )
    .toBe("livre");
}

for (const vp of viewports) {
  test.describe(`segunda via pública do Celomar · ${vp.name}`, () => {
    test.use({ viewport: vp.viewport, isMobile: vp.mobile, hasTouch: vp.mobile });

    test("cliente informa CPF, valida o código e chega à tela de pagamento Pix", async ({
      page,
    }, testInfo) => {
      await page.goto("/segunda-via");
      await expect(page.locator(".sc-header strong")).toHaveText("Celomar");
      await expect(page.getByRole("heading", { name: "Consulte suas parcelas" })).toBeVisible();
      await expectNoHorizontalScroll(page);
      await screenshot(page, testInfo, `60-segunda-via-cpf-${vp.name}`);

      await page.getByLabel("CPF ou CNPJ").fill("52998224725");
      await page.getByRole("button", { name: /Receber código/ }).click();
      await expect(page.getByRole("heading", { name: "Digite o código" })).toBeVisible();
      await expectHeaderUncovered(page);
      await page.getByLabel("Código de segurança").fill("123456");
      await screenshot(page, testInfo, `61-segunda-via-otp-${vp.name}`);
      await page.getByRole("button", { name: "Acessar parcelas" }).click();

      await expect(page.getByRole("heading", { name: "Escolha uma parcela" })).toBeVisible();
      await expect(page.getByRole("button", { name: SALE }).first()).toBeVisible();
      await expect(page.getByRole("button", { name: RENTAL }).first()).toBeVisible();
      await expectHeaderUncovered(page);
      await screenshot(page, testInfo, `62-segunda-via-parcelas-${vp.name}`);
      const first = page.getByRole("button", { name: SALE }).first();
      await first.click();
      await expect(first).toHaveAttribute("aria-pressed", "true");
      await page.getByRole("button", { name: "Emitir Pix" }).click();

      await expect(page.getByRole("heading", { name: "Pix disponível" })).toBeVisible();
      await expect(page.locator(".sc-code-box code")).toBeVisible();
      await expect(page.getByRole("button", { name: "Copiar" })).toBeVisible();
      await expectHeaderUncovered(page);
      await expectNoHorizontalScroll(page);
      await screenshot(page, testInfo, `63-segunda-via-pagamento-${vp.name}`);
    });

    test("parcela da locação semanal gera boleto", async ({ page }, testInfo) => {
      await page.goto("/segunda-via");
      await openReceivables(page);
      const rental = page.getByRole("button", { name: RENTAL }).first();
      await rental.click();
      await expect(rental).toHaveAttribute("aria-pressed", "true");
      await page.getByRole("button", { name: "Emitir boleto" }).click();

      await expect(page.getByRole("heading", { name: "Boleto disponível" })).toBeVisible();
      await expect(page.locator(".sc-code-box code")).toBeVisible();
      await expectNoHorizontalScroll(page);
      await screenshot(page, testInfo, `64-segunda-via-boleto-${vp.name}`);
    });
  });
}

test("segunda via recusa identificador incompleto", async ({ page }) => {
  await page.goto("/segunda-via");
  await page.getByLabel("CPF ou CNPJ").fill("123");
  await page.getByRole("button", { name: /Receber código/ }).click();
  await expect(page.getByRole("alert")).toContainText("Faltam números");
  await expect(page.getByRole("heading", { name: "Consulte suas parcelas" })).toBeVisible();
});
