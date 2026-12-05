import { expect, test } from "@playwright/test";
import { isAppRequest } from "./network-helpers";

test.describe("cadastro manual fake → Customer 360", () => {
  test("valida CPF antes de aceitar o cadastro", async ({ page }) => {
    await page.goto("/clientes/novo");
    await page.getByLabel("Nome completo").fill("Cadastro inválido E2E");
    await page.getByLabel("CPF").fill("11111111111");
    await page.getByLabel("Telefone").fill("41999990000");
    await page.getByLabel("Vendedor responsável").selectOption({ index: 1 });
    await page.getByLabel("Origem do cliente").selectOption("PREEXISTING");
    await page.getByRole("button", { name: "Cadastrar cliente" }).click();

    await expect(page.getByText("Informe um CPF válido.")).toBeVisible();
    await expect(page).toHaveURL(/\/clientes\/novo$/);
  });

  test("cria o cliente sintético e abre o registro pelo ID retornado sem chamar provider", async ({
    page,
  }) => {
    const providerRequests: string[] = [];
    const baseURL = test.info().project.use.baseURL;
    page.on("request", (request) => {
      const url = request.url();
      // Módulos do próprio dev server (ex.: /src/lib/supabase.ts) não são chamadas a provider.
      if (!isAppRequest(url, baseURL) && /supabase|asaas|mobimedical|assinatura/i.test(url)) {
        providerRequests.push(url);
      }
    });

    await page.goto("/clientes/novo");
    await page.getByLabel("Nome completo").fill("Cadastro Manual E2E");
    await page.getByLabel("CPF").fill("52998224725");
    await page.getByLabel("Telefone").fill("41999990000");
    await page.getByLabel("E-mail (opcional)").fill("cadastro.e2e@example.com");
    const sellerSelect = page.getByLabel("Vendedor responsável");
    await sellerSelect.selectOption({ index: 1 });
    const selectedSellerId = await sellerSelect.inputValue();
    await page.getByLabel("Origem do cliente").selectOption("PREEXISTING");
    await page.getByRole("button", { name: "Adicionar dependente" }).click();
    await page.getByLabel("Nome do dependente 1").fill("Dependente Sintético");
    await page.getByLabel("Parentesco").fill("Filho");
    await page.getByRole("button", { name: "Cadastrar cliente" }).click();

    await expect(page).toHaveURL(/\/clientes\/c360-demo-/);
    await expect(page.getByRole("heading", { name: "Cadastro Manual E2E" })).toBeVisible();
    await expect(page.getByText("Cliente preexistente")).toBeVisible();
    await expect(page.getByText(`Responsável: ${selectedSellerId}`)).toBeVisible();
    await expect(page.locator(".yatta-badge").filter({ hasText: "Ativo" })).toBeVisible();
    await expect(page.locator(".yatta-badge").filter({ hasText: "Sem contrato" })).toBeVisible();
    await expect(page.locator(".yatta-badge").filter({ hasText: "Não iniciado" })).toBeVisible();
    await expect(page.locator(".yatta-badge").filter({ hasText: "Não ativado" })).toBeVisible();
    await expect(page.getByText("Nenhuma fusão automática pendente")).toBeVisible();
    expect(providerRequests).toEqual([]);
  });
});
