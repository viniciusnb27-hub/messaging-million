import type { Page } from "@playwright/test";
import { expect, test } from "@playwright/test";

async function openGaming(page: Page, identifier: string) {
  await page.goto("/login");
  await page.getByLabel(/login/i).fill(identifier);
  await page.getByLabel(/senha/i).fill("academy");
  await page.getByRole("button", { name: /^entrar$/i }).click();
  await page.getByRole("button", { name: /entrar na mobimedical/i }).click();
  await expect(page).toHaveURL(/\/app\/dashboard$/);
  await page.getByRole("link", { name: /entrar no jogo/i }).click();
  await expect(page).toHaveURL(/\/app\/gaming$/);
}

test("seller completes the restaurant mission through the accessible Gaming flow", async ({ page }, testInfo) => {
  await openGaming(page, `gaming-${testInfo.project.name}@yatta.academy`);
  await expect(page.getByRole("heading", { name: /opera[cç][aã]o cuidado real/i })).toBeVisible();
  await page.getByRole("link", { name: /(entrar|continuar) na miss[aã]o/i }).click();
  await expect(page.getByRole("button", { name: /modo essencial/i })).toBeVisible();
  await page.getByRole("button", { name: /modo essencial/i }).click();

  const mobile = (page.viewportSize()?.width ?? 1280) < 1280;
  if (mobile) await page.getByRole("tab", { name: /pistas/i }).click();

  await page.getByRole("button", { name: /investigar pista: quadro de escala/i }).click();
  await expect(page.getByRole("button", { name: /investigar pista: quadro de escala/i })).toBeDisabled();
  await expect.poll(() => page.evaluate(() => localStorage.getItem("yatta:gamedata:cozinha-nao-pode-parar:checkpoint")?.includes("shift-board") ?? false)).toBe(true);
  await page.reload();
  if (mobile) await page.getByRole("tab", { name: /pistas/i }).click();
  await expect(page.getByRole("button", { name: /investigar pista: quadro de escala/i })).toBeDisabled();

  for (const clue of ["Aviso de faltas", "Registro noturno", "Gerente de operações", "Material de SST"]) {
    await page.getByRole("button", { name: new RegExp(`investigar pista: ${clue}`, "i") }).click();
  }
  if (mobile) await page.getByRole("tab", { name: /conversa/i }).click();
  for (const action of ["Entender o acesso atual", "Investigar a dor operacional", "Explorar o impacto", "Construir benefício esperado", "Responder a dúvida sobre NR-1 com segurança", "Conduzir para a próxima conversa"]) {
    await page.getByRole("button", { name: new RegExp(action, "i") }).click();
  }
  await page.getByRole("button", { name: /encerrar e analisar/i }).click();
  await expect(page.getByText(/miss[aã]o bem conduzida/i)).toBeVisible();
  await page.getByRole("link", { name: /ver debriefing/i }).click();
  await expect(page.getByRole("heading", { name: /o que sua condu[cç][aã]o gerou/i })).toBeVisible();
  await expect(page.getByText(/diagn[oó]stico e spin/i)).toBeVisible();
  await page.getByRole("link", { name: /refazer miss[aã]o/i }).last().click();
  await expect(page.getByText(/preparando miss[aã]o|miss[aã]o atual/i)).toBeVisible();
});

test("seller receives persisted feedback in Plantão Comercial", async ({ page }, testInfo) => {
  await openGaming(page, `gaming-practice-${testInfo.project.name}@yatta.academy`);
  await page.goto("/app/gaming/plantao");
  await expect(page.getByRole("heading", { name: /plant[aã]o comercial/i })).toBeVisible();
  await page.getByRole("button", { name: /antes de valores, posso entender/i }).click();
  await expect(page.getByText(/boa decis[aã]o/i)).toBeVisible();
  await expect(page.getByText(/\+20 xp/i)).toBeVisible();
});

test("seller travels through the cinematic city and enters the approved restaurant experience", async ({ page }, testInfo) => {
  test.setTimeout(120_000);
  await openGaming(page, `gaming-visual-${testInfo.project.name}@yatta.academy`);
  await page.getByRole("link", { name: /abrir mapa/i }).click();
  await expect(page.getByRole("img", { name: /cidade noturna com distritos/i })).toBeVisible();
  await expect(page.getByText(/missão atual/i)).toBeVisible();
  const avatar = page.getByTestId("city-avatar");
  await expect(avatar).toBeVisible();
  await page.getByRole("button", { name: /entrar na missão/i }).click();
  await expect(page.getByRole("status")).toContainText(/consultor em deslocamento|preparando distrito/i);
  await expect(avatar).toHaveAttribute("data-travel-state", /walking|arrived|transitioning/);
  await page.getByRole("link", { name: /modo guiado/i }).click();
  const hybridScene = page.getByText(/cenário híbrido otimizado/i);
  await expect(hybridScene).toBeVisible();
  if ((page.viewportSize()?.width ?? 1280) >= 640) {
    await expect(page.getByRole("button", { name: /conversar com marina/i }).first()).toBeVisible();
  }
  const renderedFrame = await page.screenshot({
    animations: "disabled",
    path: `.omx/artifacts/gaming-visual/restaurant-approved-${testInfo.project.name}.png`,
  });
  expect(renderedFrame.byteLength).toBeGreaterThan(10_000);
});
