import { expect, test } from "@playwright/test";
import { expectNoHorizontalScroll, onlyForCelomar, screenshot, viewports } from "./celomar-helpers";

onlyForCelomar();

for (const vp of viewports) {
  test.describe(`recebimentos do Celomar · ${vp.name}`, () => {
    test.use({ viewport: vp.viewport, isMobile: vp.mobile, hasTouch: vp.mobile });

    test("card Recebimentos abre com Asaas em Sandbox (padrão do tenant)", async ({
      page,
    }, testInfo) => {
      await page.goto("/integracoes");
      const card = page.locator("#recebimentos");
      await expect(card.getByRole("heading", { name: "Recebimentos" })).toBeVisible();
      const status = card.getByLabel("Status dos recebimentos");
      await expect(status).toBeVisible();
      await screenshot(page, testInfo, `50-recebimentos-inicial-${vp.name}`);
      await expect(status).toContainText("Asaas · Sandbox (testes)");
      await expect(card.getByRole("radio", { name: /Asaas/ })).toBeChecked();
      await expect(card.getByRole("radio", { name: /Sandbox/ })).toBeChecked();
    });

    test("administrador escolhe Asaas em Sandbox e vê o passo a passo da chave", async ({
      page,
    }, testInfo) => {
      await page.goto("/integracoes");
      const card = page.locator("#recebimentos");
      await card.getByRole("radio", { name: /Asaas/ }).check();
      await expect(card.getByRole("group", { name: "Ambiente do Asaas" })).toBeVisible();
      await card.getByRole("radio", { name: /Sandbox/ }).check();
      const save = card.getByRole("button", { name: "Salvar gateway" });
      if (await save.isEnabled()) {
        await save.click();
        await expect(page.getByText("Gateway de recebimento salvo.")).toBeVisible();
      }
      const status = card.getByLabel("Status dos recebimentos");
      await expect(status).toContainText("Asaas · Sandbox (testes)");
      await expect(status).toContainText("Chave pendente");
      await expect(status).toContainText("Webhook pendente");
      await expect(
        card.getByRole("heading", { name: "Configurar o Asaas · Sandbox (testes)" }),
      ).toBeVisible();
      await expect(card.getByText("sandbox.asaas.com").first()).toBeVisible();
      await expectNoHorizontalScroll(page);
      await screenshot(page, testInfo, `51-recebimentos-asaas-sandbox-${vp.name}`);
    });
  });
}

test("com Asaas ativo, o card do portal de segunda via não fala em Manual", async ({ page }) => {
  await page.goto("/integracoes");
  const card = page.locator("#recebimentos");
  await card.getByRole("radio", { name: /Asaas/ }).check();
  const save = card.getByRole("button", { name: "Salvar gateway" });
  if (await save.isEnabled()) await save.click();
  await expect(card.getByLabel("Status dos recebimentos")).toContainText("Asaas");
  const portal = page.locator(".integration-grid > *").filter({ hasText: "Portal de segunda via" });
  await expect(portal).toBeVisible();
  await expect(portal).toContainText("Asaas");
  await expect(portal).not.toContainText("Manual");
});
