import { expect, test } from "@playwright/test";

test("abre o dashboard e navega para clientes", async ({ page }) => {
  await page.goto("/");
  await expect(page.getByRole("heading", { name: "Início", level: 2 })).toBeVisible();
  await page.getByRole("link", { name: "Clientes e empresas", exact: true }).click();
  await expect(page.getByRole("heading", { name: "Clientes e empresas" })).toBeVisible();
});

test("completa fluxo básico do onboarding mock", async ({ page }) => {
  await page.goto("/onboarding");
  await expect(page.getByRole("heading", { name: "Escolha a proteção" })).toBeVisible();
  await page.getByRole("button", { name: /Continuar/ }).click();

  await page.getByLabel("Nome completo").fill("Cliente de Teste");
  await page.getByLabel("CPF").fill("12345678901");
  await page.getByLabel("Data de nascimento").fill("1990-01-01");
  await page.getByLabel("WhatsApp").fill("41999999999");
  await page.getByLabel("E-mail").fill("cliente@example.com");
  await page.getByRole("button", { name: /Continuar/ }).click();
  await page.getByRole("button", { name: /Continuar/ }).click();

  await page.getByText(/Li o aviso de privacidade/).click();
  await page.getByRole("button", { name: "Concluir simulação" }).click();
  await expect(page.getByRole("heading", { name: "Contratação simulada concluída" })).toBeVisible();
});

test("abre a gestão de vendedores e filtra a equipe", async ({ page }) => {
  await page.goto("/");
  await page.getByRole("link", { name: "Equipe comercial", exact: true }).click();

  await expect(page.getByRole("heading", { name: "Gestão de vendedores", level: 1 })).toBeVisible();
  await expect(page.getByText("Vendedor Demo 01", { exact: true })).toBeVisible();

  await page.getByLabel("Buscar vendedor").fill("Supervisora");
  await expect(page.getByRole("row", { name: /Supervisora Demo Supervisora/ })).toBeVisible();
  await expect(page.getByRole("row", { name: /Vendedor Demo 01/ })).not.toBeVisible();
});

test("abre o cadastro genérico de contraparte de ativos", async ({ page }) => {
  await page.goto("/clientes");
  await page.getByRole("link", { name: "Nova contraparte" }).click();

  await expect(page).toHaveURL(/\/operacoes\/nova\?tipo=counterparty$/);
  await expect(page.getByRole("heading", { name: "Novo cliente ou empresa" })).toBeVisible();
  await expect(page.getByLabel("Nome ou razão social")).toBeVisible();
  await expect(page.getByLabel("CPF ou CNPJ")).toBeVisible();
  await expect(page.getByLabel("WhatsApp de cobrança")).toBeVisible();
});
