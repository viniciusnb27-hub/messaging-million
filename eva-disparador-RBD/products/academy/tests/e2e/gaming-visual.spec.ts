import { expect, test } from "@playwright/test";

test("records the city travel handoff without horizontal overflow", async ({ browser }, testInfo) => {
  test.skip(testInfo.project.name !== "chromium-desktop", "A single desktop recording is the release artifact.");

  const context = await browser.newContext({
    baseURL: testInfo.project.use.baseURL as string,
    viewport: { width: 1440, height: 900 },
    recordVideo: {
      dir: ".omx/artifacts/gaming-visual",
      size: { width: 1440, height: 900 },
    },
  });
  const page = await context.newPage();

  await page.goto("/login");
  await page.getByLabel(/login/i).fill("gaming-visual-recording@yatta.academy");
  await page.getByLabel(/senha/i).fill("academy");
  await page.getByRole("button", { name: /^entrar$/i }).click();
  await page.getByRole("button", { name: /entrar na mobimedical/i }).click();
  await page.getByRole("link", { name: /entrar no jogo/i }).click();
  await page.getByRole("link", { name: /abrir mapa/i }).click();

  await expect(page.getByTestId("city-avatar")).toBeVisible();
  await page.screenshot({ path: ".omx/artifacts/gaming-visual/city-before-travel.png", animations: "disabled" });
  await page.getByRole("button", { name: /entrar na missão/i }).click();
  await expect(page.getByTestId("city-avatar")).toHaveAttribute("data-travel-state", "walking");
  await page.waitForTimeout(900);
  await page.screenshot({ path: ".omx/artifacts/gaming-visual/city-during-travel.png" });

  await page.getByRole("link", { name: /modo guiado/i }).click();
  await expect(page.getByText(/cenário híbrido otimizado/i)).toBeVisible();
  await page.screenshot({ path: ".omx/artifacts/gaming-visual/restaurant-hybrid-approved.png", animations: "disabled" });

  const hasHorizontalOverflow = await page.evaluate(() => document.documentElement.scrollWidth > document.documentElement.clientWidth + 1);
  expect(hasHorizontalOverflow).toBe(false);
  await context.close();
});
