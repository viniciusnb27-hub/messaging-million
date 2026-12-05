import { expect, test, type Page } from "./network-guard";
import { EVA_V11_MODULES } from "../../src/lib/eva/v11/modules";

// Manual da EVA → "Status do cliente e dono do lead" at the two sizes the
// owner cares about: phone (375px) and desktop (1440px). Synthetic Diretoria
// session and empty Supabase, same as c-level-menu.spec.ts.
test.use({ bypassCSP: true });

const SUPABASE = "http://127.0.0.1:54331";
const APP_ORIGIN = `http://127.0.0.1:${process.env.EVA_E2E_PORT ?? "3101"}`;
const USER_ID = "diretoria-e2e";
const empresa = {
  id: "empresa-mobi-e2e",
  name: "MobiMedical Sintética",
  slug: "mobi-e2e",
  active: true,
};
const featureFlags = Object.fromEntries(
  EVA_V11_MODULES.filter((module) => module.flag && !module.key.startsWith("vender.")).map(
    (module) => [module.flag, true],
  ),
);
const PATH = "/sistema/manual/status-e-leads";
const SECTIONS = [
  "Status do cliente",
  "Cortesia",
  "Degustação",
  "Leads e canais",
  "Comissão",
  "Captação por anúncios",
  "Eva como fonte do cadastro",
];

function jwt(userId: string) {
  const enc = (value: unknown) => Buffer.from(JSON.stringify(value)).toString("base64url");
  return `${enc({ alg: "none", typ: "JWT" })}.${enc({ sub: userId, role: "authenticated", exp: Math.floor(Date.now() / 1000) + 3600 })}.synthetic-signature`;
}

async function asDiretoria(page: Page) {
  const json = (body: unknown) => ({
    status: 200,
    contentType: "application/json",
    body: JSON.stringify(body),
  });
  const user = {
    id: USER_ID,
    aud: "authenticated",
    role: "authenticated",
    email: `${USER_ID}@example.test`,
  };
  const session = {
    access_token: jwt(USER_ID),
    refresh_token: "synthetic-refresh",
    token_type: "bearer",
    expires_in: 3600,
    expires_at: Math.floor(Date.now() / 1000) + 3600,
    user,
  };
  await page.addInitScript(
    ({ session, empresaId, userId }) => {
      localStorage.setItem("sb-127-auth-token", JSON.stringify(session));
      localStorage.setItem(`eva:selected-empresa:${userId}`, empresaId);
    },
    { session, empresaId: empresa.id, userId: USER_ID },
  );
  await page.route("**/*", async (route) => {
    const url = route.request().url();
    if (!url.startsWith(SUPABASE)) {
      if (new URL(url).origin === APP_ORIGIN) return route.continue();
      return route.abort();
    }
    if (url.includes("/auth/v1/user")) return route.fulfill(json(user));
    if (url.includes("/rest/v1/user_roles")) return route.fulfill(json([{ role: "c_level" }]));
    if (url.includes("/rest/v1/profiles")) return route.fulfill(json({ active: true }));
    if (url.includes("/rest/v1/crm_empresa_members"))
      return route.fulfill(json([{ role: "c_level", crm_empresas: empresa }]));
    if (url.includes("/rest/v1/rpc/eva_list_available_empresas"))
      return route.fulfill(json([{ ...empresa, role: "c_level" }]));
    if (url.includes("/rest/v1/rpc/eva_my_runtime_context"))
      return route.fulfill(
        json({
          userId: USER_ID,
          empresaId: empresa.id,
          roles: ["c_level"],
          positionKeys: [],
          capabilities: ["*"],
          businessUnitIds: [],
          primaryBusinessUnitId: null,
          featureFlags,
          ownerCLevel: true,
          degraded: false,
        }),
      );
    if (url.includes("/rest/v1/rpc/eva_my_operations"))
      return route.fulfill(json([{ empresa_id: empresa.id, role: "c_level" }]));
    if (url.includes("/rest/v1/") || url.includes("/functions/v1/")) return route.fulfill(json([]));
    return route.abort();
  });
}

async function openManual(page: Page) {
  const errors: string[] = [];
  page.on("pageerror", (error) => errors.push(`${error.name}: ${error.message}`));
  await asDiretoria(page);
  await page.goto(PATH);
  await expect(
    page.getByRole("heading", { level: 2, name: "Status do cliente e dono do lead" }),
  ).toBeVisible();
  await page.waitForLoadState("networkidle", { timeout: 10_000 }).catch(() => undefined);
  return errors;
}

async function noHorizontalScroll(page: Page) {
  const overflow = await page.evaluate(
    () => document.documentElement.scrollWidth - document.documentElement.clientWidth,
  );
  expect(overflow).toBeLessThanOrEqual(0);
}

test.describe("Regras comerciais no Manual da EVA", () => {
  // Playwright needs the destructured fixtures argument even when it is empty.
  // eslint-disable-next-line no-empty-pattern
  test.beforeEach(({}, testInfo) => {
    test.skip(testInfo.project.name !== "desktop-chromium", "Both sizes run from one project.");
  });

  test("celular 375px: acordeão, cartões e tabela empilhada sem rolagem lateral", async ({
    page,
  }) => {
    await page.setViewportSize({ width: 375, height: 812 });
    const errors = await openManual(page);
    const sections = page.locator("details[data-section]");
    await expect(sections).toHaveCount(SECTIONS.length);
    await expect(sections.nth(0)).toHaveAttribute("open", "");
    await expect(sections.nth(1)).not.toHaveAttribute("open", "");
    await expect(page.getByTestId("status-card-DEGUSTACAO")).toBeVisible();
    await expect(page.getByTestId("status-card-CANCELADO")).toBeVisible();
    // The wide table is replaced by stacked cards on a phone.
    await expect(page.locator("[data-testid=status-matrix] table")).toBeHidden();
    await expect(
      page
        .getByTestId("status-matrix")
        .locator("dt", { hasText: /^Cobrança$/ })
        .first(),
    ).toBeVisible();
    await noHorizontalScroll(page);
    await page.locator("#cortesia").getByRole("heading", { level: 3, name: "Cortesia" }).click();
    await expect(sections.nth(1)).toHaveAttribute("open", "");
    await expect(page.getByTestId("rules-cortesia")).toBeVisible();
    await noHorizontalScroll(page);
    expect(errors).toEqual([]);
  });

  test("desktop 1440px: tudo aberto, tabela, selos e índice lateral", async ({ page }) => {
    await page.setViewportSize({ width: 1440, height: 900 });
    const errors = await openManual(page);
    const sections = page.locator("details[data-section]");
    await expect(sections).toHaveCount(SECTIONS.length);
    for (let index = 0; index < SECTIONS.length; index += 1) {
      await expect(sections.nth(index)).toHaveAttribute("open", "");
    }
    await expect(page.locator("[data-testid=status-matrix] table")).toBeVisible();
    await expect(page.getByText("Em construção").first()).toBeVisible();
    await expect(page.getByText("Em produção").first()).toBeVisible();
    const outline = page.getByRole("complementary", { name: "Nesta página" });
    await expect(outline).toBeVisible();
    for (const title of SECTIONS) await expect(outline.getByText(title)).toBeVisible();
    await noHorizontalScroll(page);
    expect(errors).toEqual([]);
  });

  test("a busca do manual acha a degustação", async ({ page }) => {
    await page.setViewportSize({ width: 375, height: 812 });
    await openManual(page);
    await page.getByLabel("Buscar no manual").fill("degustação 7 dias");
    await expect(page.getByText(/resultado/).first()).toBeVisible();
    await noHorizontalScroll(page);
  });
});
