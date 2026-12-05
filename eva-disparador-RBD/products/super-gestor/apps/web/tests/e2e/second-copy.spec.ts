import { expect, test } from "@playwright/test";

test("emite uma segunda via universal com CPF/CNPJ e OTP no modo demonstrativo", async ({
  page,
}) => {
  await page.goto("/segunda-via");
  await expect(page.getByRole("heading", { name: "Consulte suas parcelas" })).toBeVisible();
  await page.getByLabel("CPF ou CNPJ").fill("52998224725");
  await page.getByRole("button", { name: /Receber código/ }).click();
  await expect(page.getByRole("heading", { name: "Digite o código" })).toBeVisible();
  await page.getByLabel("Código de segurança").fill("123456");
  await page.getByRole("button", { name: "Acessar parcelas" }).click();
  await expect(page.getByRole("heading", { name: "Escolha uma parcela" })).toBeVisible();
  await expect(page.getByRole("button", { name: /Selecionar parcela 1/ })).toBeVisible();
  const receivable = page.getByRole("button", { name: /Selecionar parcela 3/ });
  await receivable.click();
  await expect(receivable).toHaveAttribute("aria-pressed", "true");
  await page.getByRole("button", { name: "Emitir Pix" }).click();
  await expect(page.getByRole("heading", { name: "Pix disponível" })).toBeVisible();
  await expect(page.locator("code")).toBeVisible();
  await expect(page.getByRole("button", { name: "Copiar" })).toBeVisible();
});
