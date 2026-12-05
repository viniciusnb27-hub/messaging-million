import { expect, test, type Page } from "@playwright/test";
import { isLocalRequest } from "./network-helpers";

function assertNoExternalCalls(page: Page) {
  const external: string[] = [];
  const baseURL = test.info().project.use.baseURL;
  page.on("request", (request: { url: () => string }) => {
    const url = request.url();
    if (!isLocalRequest(url, baseURL)) {
      external.push(url);
    }
  });
  return async () => expect(external, "modo demo não deve fazer chamadas externas").toEqual([]);
}

test("equipe comercial cria vendedor somente na sessão demo", async ({ page }) => {
  const assertSafe = assertNoExternalCalls(page);
  await page.goto("/equipe");
  await expect(page.getByRole("heading", { name: "Equipe comercial", level: 2 })).toBeVisible();
  await expect(page.getByRole("note").getByText("Demonstração segura")).toBeVisible();

  await page.getByRole("button", { name: "Novo vendedor" }).click();
  await page.getByLabel("Nome completo").fill("Vendedor E2E Sintético");
  await page.getByLabel("E-mail de trabalho").fill("vendedor.e2e@example.test");
  await page
    .locator("label.field")
    .nth(2)
    .locator("select")
    .selectOption({ label: "Equipe Principal" });
  await page.locator("label.field").nth(3).locator("select").selectOption("3");
  await page.getByRole("button", { name: "Salvar vendedor" }).click();

  await expect(page.getByRole("status")).toContainText("somente nesta demonstração local");
  await expect(page.getByText("Vendedor E2E Sintético", { exact: true })).toBeVisible();
  await expect(
    page.getByRole("heading", { name: /Perfil · Vendedor E2E Sintético/ }),
  ).toBeVisible();
  await assertSafe();
});

test("contrato demo percorre rascunho, revisão e aprovação interna", async ({ page }) => {
  const assertSafe = assertNoExternalCalls(page);
  await page.goto("/contratos");
  await expect(
    page.getByRole("heading", { name: "Contratos", exact: true, level: 2 }),
  ).toBeVisible();
  await page.getByRole("button", { name: "Criar rascunho" }).click();
  await page.getByLabel("Cliente").fill("Cliente E2E Sintético");
  await page.getByLabel("Tipo de benefício").selectOption({ label: "Telemedicina" });
  await page.getByRole("button", { name: "Salvar rascunho" }).click();

  await expect(page.getByRole("status")).toContainText(
    "Rascunho criado somente nesta demonstração local",
  );
  await expect(page.getByRole("button", { name: "CL-DEMO-0004" })).toBeVisible();
  await page.getByRole("button", { name: "Enviar para revisão" }).click();
  await expect(page.locator(".yatta-badge").filter({ hasText: "EM REVISÃO" }).last()).toBeVisible();
  await page.getByRole("button", { name: "Aprovar internamente" }).click();
  await expect(
    page.locator(".yatta-badge").filter({ hasText: "APROVADO INTERNAMENTE" }).last(),
  ).toBeVisible();
  await expect(page.getByText("sem assinatura jurídica")).toBeVisible();
  await assertSafe();
});

test("telemedicina demo mostra estados sintéticos sem acesso clínico externo", async ({ page }) => {
  const assertSafe = assertNoExternalCalls(page);
  await page.goto("/telemedicina");
  await expect(page.getByRole("heading", { name: "Telemedicina", level: 2 })).toBeVisible();
  await expect(page.getByText("Fluxo em homologação")).toBeVisible();
  await expect(
    page.getByRole("region", { name: "Resumo da telemedicina" }).getByText("Aguardando acesso"),
  ).toBeVisible();
  await expect(page.getByRole("table").getByText("Disponível").first()).toBeVisible();
  await expect(page.getByText(/Os dados desta tela são fictícios/)).toBeVisible();
  await expect(page.getByRole("button", { name: /Reenviar orientação/ }).first()).toBeDisabled();
  await assertSafe();
});
