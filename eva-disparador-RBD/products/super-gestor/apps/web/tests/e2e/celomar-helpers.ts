import { mkdirSync } from "node:fs";
import path from "node:path";
import { expect, test, type Page, type TestInfo } from "@playwright/test";

/**
 * Specs da jornada do Celomar (modo mock). Rodam só quando o web foi gerado com o
 * tenant do Celomar e o ambiente avisa isso explicitamente:
 *
 *   pnpm client:celomar:validate        # regrava apps/web/src/config/tenant.generated.json
 *   E2E_TENANT=celomar-patrimonio VITE_USE_MOCKS=true pnpm --filter @yatta/web test:e2e celomar-
 *
 * Sem E2E_TENANT=celomar-patrimonio as specs são ignoradas, para não quebrar a
 * suíte padrão (tenant Luto Cruzeiro). CELOMAR_SCREENSHOTS_DIR, se definido,
 * recebe as capturas das telas principais.
 */
export const CELOMAR_SLUG = "celomar-patrimonio";

export function onlyForCelomar() {
  test.skip(
    process.env.E2E_TENANT !== CELOMAR_SLUG,
    `Defina E2E_TENANT=${CELOMAR_SLUG} e gere o tenant com pnpm client:celomar:validate.`,
  );
}

export const viewports = [
  { name: "desktop", viewport: { width: 1440, height: 900 }, mobile: false },
  { name: "celular", viewport: { width: 390, height: 844 }, mobile: true },
] as const;

export type ViewportCase = (typeof viewports)[number];

/** Códigos internos que não podem aparecer para o usuário final. */
export const ENGLISH_CODE =
  /\b(ACTIVE|INACTIVE|OVERDUE|OPEN|PAID|PENDING|SOLD|RENTED|LEASED|AVAILABLE|COMPLETED|CANCELL?ED|DRAFT|WEEKLY|MONTHLY|DAILY|INSTALLMENT|CASH|PRICE|LINEAR|HEALTHY|FAKE|SANDBOX|PRODUCTION|PERSON|LEGAL_ENTITY|OWNER|DRIVER|SHARED|VEHICLE|PROPERTY|[A-Z]+_[A-Z_]+)\b|[a-z]+_[a-z]+/;

export async function screenshot(page: Page, testInfo: TestInfo, name: string) {
  const dir = process.env.CELOMAR_SCREENSHOTS_DIR;
  const file = `${name}.png`;
  if (dir) {
    mkdirSync(dir, { recursive: true });
    await page.screenshot({ path: path.join(dir, file), fullPage: true });
  } else {
    await testInfo.attach(file, {
      body: await page.screenshot({ fullPage: true }),
      contentType: "image/png",
    });
  }
}

/** Em celular o menu lateral fica fechado: abre antes de navegar. */
export async function openMenu(page: Page, mobile: boolean) {
  if (mobile) await page.getByRole("button", { name: "Abrir menu" }).click();
  const nav = page.getByRole("navigation", { name: "Navegação principal" });
  await expect(nav).toBeVisible();
  return nav;
}

export async function expandGroup(page: Page, group: string) {
  const toggle = page.getByRole("button", { name: group, exact: true });
  if ((await toggle.getAttribute("aria-expanded")) !== "true") await toggle.click();
}

export async function expectNoHorizontalScroll(page: Page) {
  const overflow = await page.evaluate(
    () => document.documentElement.scrollWidth - document.documentElement.clientWidth,
  );
  expect(overflow, "a página não deve rolar na horizontal").toBeLessThanOrEqual(1);
}

/** Texto visível da área principal (sem o menu lateral). */
export async function mainText(page: Page) {
  return page.locator("main").innerText();
}

export function isoDate(daysFromToday: number) {
  const date = new Date();
  date.setDate(date.getDate() + daysFromToday);
  return date.toISOString().slice(0, 10);
}
