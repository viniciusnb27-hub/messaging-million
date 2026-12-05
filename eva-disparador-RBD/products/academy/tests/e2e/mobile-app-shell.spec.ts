import type { Page } from "@playwright/test";
import { expect, test } from "@playwright/test";

async function loginAsSeller(page: Page) {
  await page.goto("/login");
  await page.getByLabel(/login/i).fill("lucas@yatta.academy");
  await page.getByLabel(/senha/i).fill("academy");
  await page.getByRole("button", { name: /^entrar$/i }).click();
  await expect(page).toHaveURL(/\/app\/companies$/);
  await expect(page.getByRole("heading", { name: /qual jornada voc[êe] quer seguir agora/i })).toBeVisible();
  await page.getByRole("button", { name: /entrar na mobimedical/i }).click();
  await expect(page).toHaveURL(/\/app\/dashboard$/);
}

test.describe("mobile app shell", () => {
  test.beforeEach(async ({ page }, testInfo) => {
    test.skip(testInfo.project.name !== "mobile", "The app shell assertions only apply to the mobile viewport.");
    await loginAsSeller(page);
  });

  test("keeps the fixed mobile navigation visible after scrolling", async ({ page }) => {
    const mobileNav = page.getByRole("navigation", { name: /mobile/i });

    await expect(mobileNav).toBeVisible();

    const beforeScroll = await mobileNav.boundingBox();
    expect(beforeScroll).not.toBeNull();

    await page.evaluate(() => window.scrollTo(0, document.body.scrollHeight));

    const afterScroll = await mobileNav.boundingBox();
    expect(afterScroll).not.toBeNull();

    const viewport = page.viewportSize();
    expect(viewport).not.toBeNull();

    expect(afterScroll!.y + afterScroll!.height).toBeLessThanOrEqual(viewport!.height);
    expect(afterScroll!.y).toBeGreaterThanOrEqual(beforeScroll!.y - 4);
  });

  test("exposes accessible mobile shell controls", async ({ page }) => {
    await expect(page.getByRole("button", { name: /abrir menu/i })).toBeVisible();
    await expect(page.getByRole("button", { name: /notifica[cç][õo]es/i })).toBeVisible();
    const mobileNav = page.getByRole("navigation", { name: /mobile/i });

    await expect(mobileNav).toBeVisible();
    await expect(mobileNav.getByRole("link", { name: /^in[íi]cio$/i })).toBeVisible();
    await expect(mobileNav.getByRole("link", { name: /aprender/i })).toBeVisible();
    await expect(mobileNav.getByRole("link", { name: /simular/i })).toBeVisible();
  });

  test("opens the side menu with primary navigation items", async ({ page }) => {
    await page.getByRole("button", { name: /abrir menu/i }).click();

    const dialog = page.getByRole("dialog");
    await expect(dialog).toBeVisible();
    await expect(dialog.getByText(/mobimedical academy/i)).toBeVisible();
    await expect(dialog.getByRole("navigation", { name: /navega[cç][ãa]o principal/i })).toBeVisible();
    await expect(dialog.getByRole("link", { name: /^in[íi]cio$/i })).toBeVisible();
    await expect(dialog.getByRole("link", { name: /aprendizado/i })).toBeVisible();
    await expect(dialog.getByRole("link", { name: /simula[cç][õo]es/i })).toBeVisible();
    await expect(dialog.getByRole("link", { name: /leads/i })).toBeVisible();
    await expect(dialog.getByRole("link", { name: /perfil/i })).toBeVisible();
  });

  test("reaches the main routes from the fixed mobile navigation", async ({ page }) => {
    const mobileNav = page.getByRole("navigation", { name: /mobile/i });

    await mobileNav.getByRole("link", { name: /^in[íi]cio$/i }).focus();
    await page.keyboard.press("Enter");
    await expect(page).toHaveURL(/\/app\/dashboard$/);

    await mobileNav.getByRole("link", { name: /aprender/i }).focus();
    await page.keyboard.press("Enter");
    await expect(page).toHaveURL(/\/app\/training$/);

    await mobileNav.getByRole("link", { name: /simular/i }).focus();
    await page.keyboard.press("Enter");
    await expect(page).toHaveURL(/\/app\/simulations$/);

    await mobileNav.getByRole("link", { name: /leads/i }).focus();
    await page.keyboard.press("Enter");
    await expect(page).toHaveURL(/\/app\/leads$/);

    await mobileNav.getByRole("link", { name: /perfil/i }).focus();
    await page.keyboard.press("Enter");
    await expect(page).toHaveURL(/\/app\/profile$/);
  });
});
