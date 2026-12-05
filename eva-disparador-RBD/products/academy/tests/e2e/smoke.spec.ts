import type { Page } from "@playwright/test";
import { expect, test } from "@playwright/test";

async function loginAsSeller(page: Page) {
  await page.goto("/login");
  await page.getByLabel(/login/i).fill("lucas@yatta.academy");
  await page.getByLabel(/senha/i).fill("academy");
  await page.getByRole("button", { name: /^entrar$/i }).click();
  await expect(page).toHaveURL(/\/app\/companies$/);
  await expect(page.getByRole("heading", { name: /qual jornada você quer seguir agora/i })).toBeVisible();
  await page.getByRole("button", { name: /entrar na mobimedical/i }).click();
  await expect(page.getByRole("link", { name: /continuar aprendizado/i })).toBeVisible();
}

test("login opens company selection before the seller dashboard", async ({ page }) => {
  await loginAsSeller(page);
  await expect(page.getByRole("heading", { name: /este é o seu próximo avanço/i })).toBeVisible();
  await expect(page.getByText(/seu score atual é/i)).toBeVisible();
});

test("Freemobi remains visible as a coming-soon Academy", async ({ page }) => {
  await page.goto("/login");
  await page.getByLabel(/login/i).fill("lucas@yatta.academy");
  await page.getByLabel(/senha/i).fill("academy");
  await page.getByRole("button", { name: /^entrar$/i }).click();

  await expect(page.getByText(/freemobi/i)).toBeVisible();
  await expect(page.getByText(/em breve/i)).toBeVisible();
});

test("quiz, flashcards and crm flows are reachable", async ({ page }) => {
  await loginAsSeller(page);
  await page.goto("/app/quiz");
  await expect(page.getByRole("heading", { name: /teste seus conhecimentos e melhore seu score/i })).toBeVisible();

  await page.goto("/app/flashcards");
  await expect(page.getByRole("heading", { name: /flashcards/i })).toBeVisible();
  await expect(page.getByText(/produto sugerido/i)).toBeVisible();

  await page.goto("/app/crm");
  await expect(page.getByRole("heading", { name: /registro que/i })).toBeVisible();
  await expect(page.getByText(/campos/i)).toBeVisible();
});

test("ai simulation page shows coaching controls", async ({ page }) => {
  await loginAsSeller(page);
  await page.goto("/app/simulations/restaurante");
  await expect(page.getByRole("heading", { name: /dono de restaurante/i })).toBeVisible();
  await expect(page.getByText(/preco fica bloqueado/i).or(page.getByText(/preço fica bloqueado/i))).toBeVisible();
  await expect(page.getByText(/perguntas spin/i)).toBeVisible();
});

test("journey, onboarding and achievements routes are reachable", async ({ page }) => {
  await loginAsSeller(page);
  await page.goto("/app/journey");
  await expect(page.getByRole("heading", { name: /caminho/i })).toBeVisible();

  await page.goto("/app/onboarding");
  await expect(page.getByRole("heading", { name: /antes dos primeiros leads/i })).toBeVisible();

  await page.goto("/app/achievements");
  await expect(page.getByRole("heading", { name: /badges/i })).toBeVisible();
});
