import { expect, test } from "@playwright/test";
import { expectNoHorizontalScroll, onlyForCelomar, screenshot, viewports } from "./celomar-helpers";

onlyForCelomar();

for (const vp of viewports) {
  test.describe(`cadastros do Celomar · ${vp.name}`, () => {
    test.use({ viewport: vp.viewport, isMobile: vp.mobile, hasTouch: vp.mobile });

    test("cadastra cliente (comprador ou motorista) pela tela de clientes", async ({
      page,
    }, testInfo) => {
      await page.goto("/clientes");
      await page.getByRole("link", { name: "Novo cliente" }).click();
      await expect(page).toHaveURL(/\/clientes\/novo$/);
      await expect(page.getByRole("heading", { name: "Novo cliente", level: 1 })).toBeVisible();
      // Cadastro de contraparte PF/PJ, sem os campos de família do Luto.
      await expect(page.getByLabel("Tipo de cliente")).toHaveValue("PERSON");
      await expect(page.getByText(/dependente|vendedor responsável/i)).toHaveCount(0);

      await page.getByLabel("Nome completo").fill("Motorista Teste E2E");
      await page.getByLabel("CPF", { exact: true }).fill("529.982.247-25");
      await page.getByLabel("WhatsApp de cobrança").fill("(41) 99999-0000");
      await page.getByLabel("E-mail de cobrança").fill("motorista.e2e@example.test");
      await page.getByLabel("CEP").fill("80010-000");
      await page.getByLabel("Logradouro").fill("Rua XV de Novembro");
      await page.getByLabel("Número", { exact: true }).fill("100");
      await page.getByLabel("Complemento").fill("Sala 2");
      await page.getByLabel("Bairro").fill("Centro");
      await page.getByLabel("Cidade").fill("Curitiba");
      await page.getByLabel("UF").selectOption("PR");
      await page.getByLabel("Número da CNH").fill("01234567890");
      await expectNoHorizontalScroll(page);
      await screenshot(page, testInfo, `10-novo-cliente-${vp.name}`);

      await page.getByRole("button", { name: "Cadastrar cliente" }).click();
      await expect(page.getByText("Cliente cadastrado no modo demonstrativo.")).toBeVisible();
      await expect(page).toHaveURL(/\/clientes$/);
      await expect(page.getByText("Motorista Teste E2E")).toBeVisible();
    });

    test("cadastra empresa (pessoa jurídica) pela tela de clientes", async ({ page }) => {
      await page.goto("/clientes/novo");
      await page.getByLabel("Tipo de cliente").selectOption("LEGAL_ENTITY");
      await expect(page.getByLabel("Número da CNH")).toHaveCount(0);
      await page.getByLabel("Razão social").fill("Transportes Teste E2E Ltda.");
      await page.getByLabel("CNPJ", { exact: true }).fill("11.222.333/0001-81");
      await page.getByLabel("E-mail de cobrança").fill("financeiro.e2e@example.test");
      await page.getByRole("button", { name: "Cadastrar cliente" }).click();
      await expect(page.getByText("Cliente cadastrado no modo demonstrativo.")).toBeVisible();
      await expect(page).toHaveURL(/\/clientes$/);
      await expect(page.getByText("Transportes Teste E2E Ltda.")).toBeVisible();
    });

    test("cadastra veículo pela tela de patrimônio", async ({ page }, testInfo) => {
      await page.goto("/patrimonio");
      await page.getByRole("link", { name: "Veículo" }).click();
      await expect(page).toHaveURL(/\/operacoes\/nova\?tipo=vehicle$/);
      await expect(page.getByRole("heading", { name: "Cadastrar veículo" })).toBeVisible();

      await page.getByLabel("Código interno").fill("VEI-E2E-001");
      await page.getByLabel("Descrição").fill("Fiat Mobi Like 1.0");
      await page.getByLabel("Placa").fill("ABC1D23");
      await page.getByLabel("Marca").fill("Fiat");
      await page.getByLabel("Modelo", { exact: true }).fill("Mobi");
      await page.getByLabel("Ano fabricação").fill("2023");
      await page.getByLabel("Ano modelo").fill("2024");
      await page.getByLabel("Uso").selectOption({ label: "Motorista de aplicativo" });
      await page.getByLabel("Custo de aquisição").fill("52.000,00");
      await page.getByLabel("Valor atual").fill("58.000,00");
      await expectNoHorizontalScroll(page);
      await screenshot(page, testInfo, `11-novo-veiculo-${vp.name}`);

      await page.getByRole("button", { name: "Salvar" }).click();
      await expect(page.getByText("Operação criada no modo demonstrativo.")).toBeVisible();
      await expect(page).toHaveURL(/\/patrimonio$/);
    });
  });
}
