import { expect, test } from "@playwright/test";

test("carrega branding do primeiro tenant", async ({ page }) => {
  await page.goto("/");
  await expect(page.getByText("Cruzeiro Life", { exact: true }).first()).toBeVisible();
  await expect(page.getByText("Uma solução Yatta Tecnologia").first()).toBeVisible();
});

test.describe("equipe Yatta", () => {
  test.beforeEach(async ({ page }) => {
    // A área interna é só da equipe Yatta: entra com o perfil de demonstração dela.
    await page.addInitScript(() => window.sessionStorage.setItem("yatta:demo-auth", "staff"));
  });

  test("membro da plataforma acessa o control plane em modo mock", async ({ page }) => {
    await page.goto("/yatta");
    await expect(
      page.getByRole("heading", { name: "Clientes da plataforma", level: 1 }),
    ).toBeVisible();
    await expect(page.getByRole("cell", { name: "luto-cruzeiro", exact: true })).toBeVisible();
  });
});

test("portal do cliente respeita os módulos do tenant", async ({ page }) => {
  await page.goto("/portal");
  await expect(page.getByRole("heading", { name: "Plano funerário" })).toBeVisible();
  await expect(page.getByRole("heading", { name: "Telemedicina" })).toBeVisible();
  await expect(page.getByRole("status")).toContainText("demonstração segura");
  await page.getByRole("button", { name: "Sair da demonstração" }).click();
  await expect(page).toHaveURL(/\/login$/);
  await expect(page.getByRole("heading", { name: "Cruzeiro Life" })).toBeVisible();
});

test("portal demo diferencia primeiro acesso, sessão expirada e permissão negada", async ({
  page,
}) => {
  for (const state of [
    ["primeiro-acesso", "PRIMEIRO ACESSO", "Configure seu primeiro acesso"],
    ["sessao-expirada", "SESSÃO EXPIRADA", "É necessário entrar novamente"],
    ["permissao-negada", "PERMISSÃO NEGADA", "Este conteúdo não está disponível"],
  ] as const) {
    await page.goto(`/portal?estado=${state[0]}`);
    await expect(page.getByText(state[1], { exact: true })).toBeVisible();
    await expect(page.getByRole("heading", { name: state[2] })).toBeVisible();
  }
});

test("login demo explica o acesso fictício e oferece credenciais sintéticas", async ({ page }) => {
  await page.goto("/portal");
  await page.getByRole("button", { name: "Sair da demonstração" }).click();
  await expect(page).toHaveURL(/\/login$/);
  await expect(page.getByRole("status")).toContainText("acesso é fictício");
  await expect(page.getByText("Acesso sugerido: demo@yatta.com.br · senha demo")).toBeVisible();
  await expect(page.getByLabel("E-mail de demonstração")).toHaveValue("demo@yatta.com.br");
  await expect(page.getByLabel("Senha")).toHaveValue("demo");
});

test("segunda via pública exige CPF/CNPJ e OTP antes de exibir parcelas", async ({ page }) => {
  await page.goto("/segunda-via");
  await expect(page.getByRole("heading", { name: "Consulte suas parcelas" })).toBeVisible();
  await page.getByLabel("CPF ou CNPJ").fill("52998224725");
  await page.getByRole("button", { name: /Receber código/ }).click();
  await expect(page.getByRole("heading", { name: "Digite o código" })).toBeVisible();
  await page.getByLabel("Código de segurança").fill("123456");
  await page.getByRole("button", { name: "Acessar parcelas" }).click();
  await expect(page.getByRole("heading", { name: "Escolha uma parcela" })).toBeVisible();
  await expect(page.getByRole("button", { name: /Selecionar parcela 1/ })).toBeVisible();
  const receivable = page.getByRole("button", { name: /Selecionar parcela 3/ });
  await receivable.click();
  await expect(receivable).toHaveAttribute("aria-pressed", "true");
  await page.getByRole("button", { name: "Emitir Pix" }).click();
  await expect(page.getByRole("heading", { name: "Pix disponível" })).toBeVisible();
});
