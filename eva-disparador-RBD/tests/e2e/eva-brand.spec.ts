import { expect, test, type Page } from "./network-guard";

function trackLegacyPortalRequests(page: Page) {
  const portalRequests: string[] = [];
  page.on("request", (request) => {
    const url = request.url();
    if (url.includes("www.yattatecnologia.com") || url.includes("/gestor-usuarios")) {
      portalRequests.push(url);
    }
  });
  return portalRequests;
}

async function mockEvaLogin(page: Page, body: object) {
  await page.addInitScript((responseBody) => {
    const nativeFetch = window.fetch.bind(window);
    window.fetch = (input, init) => {
      const url =
        typeof input === "string" ? input : input instanceof Request ? input.url : input.url;
      return url.includes("/functions/v1/eva-auth-login")
        ? Promise.resolve(
            new Response(JSON.stringify(responseBody), {
              status: 401,
              headers: { "content-type": "application/json" },
            }),
          )
        : nativeFetch(input, init);
    };
  }, body);
}

// The loopback test server is not the patient host, so /login renders the EVA
// management surface: e-mail and password up front, no patient self-service.
// The patient surface is covered by tests/unit/login-surface.test.tsx.
async function waitForEvaLoginReady(page: Page) {
  await expect(page.getByLabel("E-mail, CPF ou CNPJ")).toBeEnabled();
  await expect(page.getByLabel("Senha")).toBeEnabled();
}

test("keeps the EVA login route inside the Supabase Auth flow", async ({ page }) => {
  const portalRequests = trackLegacyPortalRequests(page);

  await page.goto("/login");

  await expect(page).toHaveURL(/\/login$/);
  await expect(page.getByRole("heading", { name: "Entrar na EVA" })).toBeVisible();
  await expect(page.getByLabel("E-mail, CPF ou CNPJ")).toBeEnabled();
  await expect(page.getByLabel("Senha")).toBeEnabled();
  await expect(page.getByRole("button", { name: "Entrar" })).toBeVisible();
  await expect(page.getByRole("button", { name: "Quero me cadastrar" })).toHaveCount(0);
  await expect(page.getByRole("button", { name: "Informar CPF ou celular" })).toHaveCount(0);
  expect(portalRequests).toEqual([]);
});

test("keeps the management login free of patient account lookups", async ({ page }) => {
  const lookupRequests: string[] = [];
  page.on("request", (request) => {
    if (request.url().includes("eva-patient-account-lookup")) lookupRequests.push(request.url());
  });
  await mockEvaLogin(page, { error: "Credenciais invalidas." });

  await page.goto("/login");
  await waitForEvaLoginReady(page);
  await page.getByLabel("E-mail, CPF ou CNPJ").fill("gestor@yatta.com.br");
  await page.getByLabel("Senha").fill("senha-qualquer");
  await page.getByRole("button", { name: "Entrar" }).click();

  await expect(page.getByText("Credenciais invalidas.")).toBeVisible();
  await expect(page.getByText("Recebemos sua solicitação.")).toHaveCount(0);
  expect(lookupRequests).toEqual([]);
});

test("keeps invalid credentials inside EVA without opening the legacy portal", async ({ page }) => {
  const portalRequests = trackLegacyPortalRequests(page);
  await mockEvaLogin(page, { error: "Credenciais invalidas." });

  await page.goto("/login?next=/franquia");
  await waitForEvaLoginReady(page);
  await page.getByLabel("E-mail, CPF ou CNPJ").fill("12345678901");
  await page.getByLabel("Senha").fill("senha-incorreta");
  await page.getByRole("button", { name: "Entrar" }).click();

  await expect(page).toHaveURL(/\/login\?next=\/franquia$/);
  await expect(page.getByText("Credenciais invalidas.")).toBeVisible();
  expect(portalRequests).toEqual([]);
});

test("shows the reset-password guidance without leaving EVA", async ({ page }) => {
  const portalRequests = trackLegacyPortalRequests(page);
  await mockEvaLogin(page, { code: "PASSWORD_RESET_REQUIRED" });

  await page.goto("/login?next=https%3A%2F%2Fexample.com");
  await waitForEvaLoginReady(page);
  await page.getByLabel("E-mail, CPF ou CNPJ").fill("12345678901");
  await page.getByLabel("Senha").fill("senha-temporaria");
  await page.getByRole("button", { name: "Entrar" }).click();

  await expect(page).toHaveURL(/\/login\?next=https%3A%2F%2Fexample\.com$/);
  await expect(page.getByText("Defina uma nova senha para continuar.")).toBeVisible();
  expect(portalRequests).toEqual([]);
});

test("uses the EVA error identity on unknown routes", async ({ page }, testInfo) => {
  await page.goto("/rota-que-nao-existe");

  await expect(page.getByRole("heading", { name: /encontrada/i })).toBeVisible();
  await expect(page.locator('img[src="/brand/eva/error-face.png"]')).toBeVisible();
  await expect(page.getByRole("link", { name: "Ir para o login" })).toBeVisible();

  await page.screenshot({ path: testInfo.outputPath("eva-404.png"), fullPage: true });
});
