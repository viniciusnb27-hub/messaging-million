import { expect, test } from "@playwright/test";

test("abre as centrais configuráveis do Super Gestor", async ({ page }) => {
  await page.goto("/workflows");
  await expect(page.getByText("Central de fluxos de trabalho")).toBeVisible();
  await page.goto("/notificacoes");
  await expect(page.getByText("Central multicanal")).toBeVisible();
  await page.goto("/modelos-documentos");
  await expect(page.getByText("Construtor de documentos")).toBeVisible();
  await page.goto("/importacoes");
  await expect(page.getByText("Perfis de importação")).toBeVisible();
  await page.goto("/fabrica-produto");
  await expect(page.getByText("Verticais disponíveis")).toBeVisible();
});

test.describe("equipe Yatta", () => {
  test.beforeEach(async ({ page }) => {
    // A área interna é só da equipe Yatta: entra com o perfil de demonstração dela.
    await page.addInitScript(() => window.sessionStorage.setItem("yatta:demo-auth", "staff"));
  });

  test("membro Yatta acessa fábrica, suporte e faturamento SaaS no modo mock", async ({ page }) => {
    await page.goto("/yatta/fabrica");
    await expect(page.getByRole("heading", { name: "Fábrica de tenants", level: 1 })).toBeVisible();
    await page.goto("/yatta/suporte");
    await expect(page.getByText("Saúde dos parceiros")).toBeVisible();
    await page.goto("/yatta/faturamento");
    await expect(page.getByText("Cobrança SaaS da Yatta")).toBeVisible();
  });
});
