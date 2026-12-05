import { expect, test } from "@playwright/test";

test.skip(process.env.VITE_TENANT_PROFILE !== "flow", "Executar com VITE_TENANT_PROFILE=flow");

test("EVA Flow apresenta núcleo genérico e seis módulos comerciais", async ({ page }) => {
  await page.goto("/assistencia");
  await expect(page).toHaveTitle(/EVA Flow/);
  await expect(page.getByRole("heading", { name: "Módulos da EVA Flow" })).toBeVisible();
  await expect(
    page.getByText("EVA Flow · contratos e recebíveis para qualquer negócio"),
  ).toBeVisible();
  for (const name of [
    "Planos funerários",
    "Telemedicina",
    "Venda de veículos",
    "Locação de veículos",
    "Gestão de Imóveis",
    "Contratos de software",
  ]) {
    await expect(page.getByText(name, { exact: true }).first()).toBeVisible();
  }
  await expect(page.getByText("1 de 6 módulos habilitados", { exact: true })).toBeVisible();
  await expect(page.getByText("Habilitado", { exact: true })).toHaveCount(1);
  await expect(page.getByText("Disponível", { exact: true })).toHaveCount(5);
  await expect(page.getByText("CRUZEIRO LIFE · YATTA TECNOLOGIA")).toHaveCount(0);
});

test("EVA Flow blocks direct routes for products not enabled in this tenant", async ({ page }) => {
  for (const path of [
    "/telemedicina",
    "/assistencia-funeraria",
    "/vendas-veiculos",
    "/locacoes-veiculos",
    "/contratos-software",
    "/despesas-ativos",
  ]) {
    await page.goto(path);
    await expect(page).toHaveURL(/\/$/);
  }
});

test("contratos e recebíveis gerais não exibem carteira patrimonial demonstrativa", async ({
  page,
}) => {
  await page.goto("/contratos");
  await expect(page.getByRole("heading", { name: "Contratos", exact: true }).first()).toBeVisible();
  await expect(page.getByText("Nenhum contrato cadastrado")).toBeVisible();
  await page.goto("/recebiveis");
  await expect(page.getByText("Nenhum recebível cadastrado")).toBeVisible();
  await expect(page.getByText("R$ 1,24 mi")).toHaveCount(0);
});
