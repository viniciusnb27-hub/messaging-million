import { expect, test } from "@playwright/test";

test("seller registration creates an Academy-only account and opens company selection", async ({ page }) => {
  await page.goto("/register");

  await expect(page.getByRole("heading", { name: /criar conta de vendedor/i })).toBeVisible();
  await expect(page.getByText(/somente ao produto.*yatta academy/i)).toBeVisible();
  await expect(page.getByLabel(/perfil|função|produto/i)).toHaveCount(0);

  await page.getByLabel(/nome completo/i).fill("Pessoa Vendedora");
  await page.getByLabel(/^e-mail$/i).fill("seller.register@yatta.test");
  await page.getByLabel(/^senha$/i).fill("SenhaForte@2026");
  await page.getByLabel(/confirmar senha/i).fill("SenhaForte@2026");
  await page.getByRole("button", { name: /criar minha conta/i }).click();

  await expect(page).toHaveURL(/\/app\/companies$/);
  await expect(page.getByRole("heading", { name: /qual jornada você quer seguir agora/i })).toBeVisible();
});
