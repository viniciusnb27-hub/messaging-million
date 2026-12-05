import { expect, test } from "@playwright/test";

test("reinicia a demonstração com confirmação e remove apenas dados fake locais", async ({
  page,
}) => {
  await page.goto("/clientes/novo");
  await page.getByLabel("Nome completo").fill("Cliente a ser removido");
  await page.getByLabel("CPF").fill("52998224725");
  await page.getByLabel("Telefone").fill("41999990000");
  await page.getByLabel("Vendedor responsável").selectOption({ index: 1 });
  await page.getByLabel("Origem do cliente").selectOption("PREEXISTING");
  await page.getByRole("button", { name: "Cadastrar cliente" }).click();
  await expect(page).toHaveURL(/\/clientes\/c360-demo-/);
  const createdCustomerUrl = page.url();

  await page.goto("/");
  await page.getByRole("button", { name: "Reiniciar demonstração" }).click();
  await expect(
    page.getByRole("dialog", { name: "Confirmar reinício da demonstração" }),
  ).toBeVisible();
  await expect(page.getByText("não altera dados externos")).toBeVisible();
  await page.getByRole("button", { name: "Confirmar reinício" }).click();

  await page.goto(createdCustomerUrl);
  await expect(page.getByText("Cliente não encontrado")).toBeVisible();
});
