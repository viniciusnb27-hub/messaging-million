import { expect, test, type Page } from "./network-guard";
import { EVA_V11_MODULES } from "../../src/lib/eva/v11/modules";

// Design system v11: a tela piloto (Saúde dos sistemas) e o catálogo abrem como Diretoria
// nos dois tamanhos que o dono usa (celular 375px e desktop 1440px), sem estouro lateral.
test.use({ bypassCSP: true });

// Todas as flags de módulo ligadas, como numa MobiMedical habilitada.
const featureFlags = Object.fromEntries(
  EVA_V11_MODULES.filter((module) => module.flag && !module.key.startsWith("vender.")).map(
    (module) => [module.flag, true],
  ),
);

const SUPABASE = "http://127.0.0.1:54331";
const APP_ORIGIN = `http://127.0.0.1:${process.env.EVA_E2E_PORT ?? "3101"}`;
const USER_ID = "diretoria-e2e";
const empresa = {
  id: "empresa-mobi-e2e",
  name: "MobiMedical Sintética",
  slug: "mobi-e2e",
  active: true,
};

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

const SIZES = [
  { name: "celular 375px", width: 375, height: 812 },
  { name: "desktop 1440px", width: 1440, height: 900 },
] as const;

async function openAs(page: Page, href: string, size: (typeof SIZES)[number]) {
  const pageErrors: string[] = [];
  page.on("pageerror", (error) => pageErrors.push(`${error.name}: ${error.message}`));
  await page.setViewportSize({ width: size.width, height: size.height });
  await asDiretoria(page);
  await page.goto(href);
  await expect(page.locator("main").first()).toBeVisible();
  await page.waitForLoadState("networkidle", { timeout: 10_000 }).catch(() => undefined);
  return pageErrors;
}

async function expectNoHorizontalScroll(page: Page) {
  const overflow = await page.evaluate(
    () => document.documentElement.scrollWidth - document.documentElement.clientWidth,
  );
  expect(overflow).toBeLessThanOrEqual(1);
}

for (const size of SIZES) {
  test(`Saúde dos sistemas (piloto) em ${size.name}`, async ({ page }, testInfo) => {
    test.skip(testInfo.project.name !== "desktop-chromium", "Os dois tamanhos rodam uma vez.");
    const pageErrors = await openAs(page, "/sistema/saude", size);
    await expect(page.getByRole("heading", { name: "Saúde dos sistemas", level: 1 })).toBeVisible();
    await expect(page.getByText("Falhas em 24 h")).toBeVisible();
    await expect(page.getByRole("button", { name: "Atualizar" })).toBeVisible();
    await expect(page.getByText("Esta página não carregou")).toHaveCount(0);
    await expectNoHorizontalScroll(page);
    expect(pageErrors).toEqual([]);
  });

  // Decisão do dono de 26/10 (item 14): o catálogo do design system saiu do menu e a URL
  // leva à visão do Sistema. A página continua no repositório.
  test(`Catálogo do design system em ${size.name} leva ao Sistema`, async ({ page }, testInfo) => {
    test.skip(testInfo.project.name !== "desktop-chromium", "Os dois tamanhos rodam uma vez.");
    const pageErrors = await openAs(page, "/sistema/design-system", size);
    await expect.poll(() => new URL(page.url()).pathname, { timeout: 15_000 }).toBe("/sistema");
    await expect(page.getByText("Esta página não carregou")).toHaveCount(0);
    await expectNoHorizontalScroll(page);
    expect(pageErrors).toEqual([]);
  });
}
