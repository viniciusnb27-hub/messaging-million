import { expect, test } from "@playwright/test";

test("Cruzeiro Life permite Gestão de Imóveis sem expor módulos de veículos", async ({ page }) => {
  await page.goto("/patrimonio");
  await expect(page).toHaveURL(/\/patrimonio$/);
  await expect(page.getByRole("heading", { name: "Imóveis cadastrados" })).toBeVisible();
  await expect(page.getByText(/Chevrolet Onix/)).toHaveCount(0);
  // O grupo da rota atual já abre expandido; só clica se estiver fechado.
  const propertyGroup = page.getByRole("button", { name: "Gestão de Imóveis" });
  if ((await propertyGroup.getAttribute("aria-expanded")) !== "true") await propertyGroup.click();
  await expect(propertyGroup).toHaveAttribute("aria-expanded", "true");
  await expect(page.getByRole("link", { name: "Locações" })).toBeVisible();

  await page.goto("/locacoes-imoveis");
  await expect(page).toHaveURL(/\/locacoes-imoveis$/);
  await expect(page.getByRole("heading", { name: "Gestão de Imóveis" }).first()).toBeVisible();

  const vehicleRoutes = [
    "/vendas-veiculos",
    "/locacoes-veiculos",
    "/despesas-ativos",
    "/operacoes/nova?tipo=vehicle",
  ];

  for (const route of vehicleRoutes) {
    await page.goto(route);
    await expect(page).toHaveURL(/\/$/);
    await expect(page.getByRole("heading", { name: "Início", level: 2 })).toBeVisible();
  }
});

test("cadastro de locação inclui imóvel, devedor e condições mensais", async ({ page }) => {
  await page.goto("/locacoes-imoveis");
  await page.getByRole("link", { name: "Nova locação" }).click();

  await expect(page).toHaveURL(/\/operacoes\/nova\?tipo=property-lease$/);
  await expect(page.getByLabel("Nome do imóvel")).toBeVisible();
  await expect(page.getByLabel("Tipo de pessoa")).toHaveValue("PERSON");
  await expect(page.getByLabel("Nome completo")).toBeVisible();
  await expect(page.getByLabel("CPF")).toBeVisible();
  await expect(page.getByLabel("Celular / WhatsApp do devedor")).toBeVisible();
  await expect(page.getByLabel("Aluguel mensal")).toBeVisible();
  await expect(page.getByLabel("Dia de vencimento")).toBeVisible();
  // Mora mensal, como no contrato de juros (docs/28, seção 2).
  await expect(page.getByLabel("Juros de mora (% a.m.)")).toBeVisible();

  await page.getByLabel("Tipo de pessoa").selectOption("LEGAL_ENTITY");
  await expect(page.getByLabel("CNPJ")).toBeVisible();
  await expect(page.getByRole("button", { name: "Consultar CNPJ" })).toBeDisabled();
  await page.getByLabel("CNPJ").fill("12.ABC.345/01DE-35");
  await expect(page.getByRole("button", { name: "Consultar CNPJ" })).toBeEnabled();
});
