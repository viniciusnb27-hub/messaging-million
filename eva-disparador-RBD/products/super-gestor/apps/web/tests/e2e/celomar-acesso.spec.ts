import { expect, test } from "@playwright/test";
import {
  expandGroup,
  expectNoHorizontalScroll,
  onlyForCelomar,
  openMenu,
  screenshot,
  viewports,
} from "./celomar-helpers";

onlyForCelomar();

for (const vp of viewports) {
  test.describe(`acesso e menu do Celomar · ${vp.name}`, () => {
    test.use({ viewport: vp.viewport, isMobile: vp.mobile, hasTouch: vp.mobile });

    test("login de demonstração mostra a marca Celomar e entra no Início", async ({
      page,
    }, testInfo) => {
      await page.goto("/login");
      await expect(page, "a tela de login de demonstração deve abrir").toHaveURL(/\/login$/);
      await expect(page.getByRole("heading", { name: "Celomar", level: 1 })).toBeVisible();
      await expect(page.getByRole("status")).toContainText("Ambiente de demonstração segura");
      await screenshot(page, testInfo, `01-login-${vp.name}`);
      await page.getByLabel("E-mail de demonstração").fill("demo@yatta.com.br");
      await page.getByLabel("Senha").fill("demo");
      await page.getByRole("button", { name: "Entrar" }).click();
      await expect(page).toHaveURL(/\/$/);
      await expect(page.getByText("OPERAÇÃO DE VEÍCULOS")).toBeVisible();
    });

    test("Sair no menu do usuário volta ao login, que continua aberto ao recarregar", async ({
      page,
    }) => {
      await page.goto("/");
      await page.getByRole("button", { name: /Menu do usuário/ }).click();
      await page.getByRole("button", { name: "Sair", exact: true }).click();
      await expect(page).toHaveURL(/\/login$/);
      await expect(page.getByRole("heading", { name: "Celomar", level: 1 })).toBeVisible();
      await page.goto("/configuracoes");
      await expect(page, "sem sessão, as telas internas pedem login").toHaveURL(/\/login$/);
      await page.reload();
      await expect(page.getByRole("button", { name: "Entrar" })).toBeVisible();
      await page.getByRole("button", { name: "Entrar" }).click();
      await expect(page).toHaveURL(/\/configuracoes$/);
      await expect(page.getByRole("heading", { name: "Configurações", level: 1 })).toBeVisible();
    });

    test("sessão demo abre o Início com a marca Celomar", async ({ page }, testInfo) => {
      await page.goto("/");
      await expect(page).toHaveTitle(/Celomar/);
      await expect(page.locator(".brand strong")).toHaveText("Celomar");
      await expect(page.getByText("Demonstração segura").first()).toBeVisible();
      await expect(page.getByText("OPERAÇÃO DE VEÍCULOS")).toBeVisible();
      const main = page.locator("main");
      await expect(main).not.toContainText(/Imóve(l|is)/);
      await expect(main).not.toContainText(/\b1 parcelas\b/);
      await expectNoHorizontalScroll(page);
      await screenshot(page, testInfo, `02-inicio-${vp.name}`);
    });

    test("menu mostra os módulos de veículos e esconde os de outros clientes", async ({
      page,
    }, testInfo) => {
      await page.goto("/");
      const nav = await openMenu(page, vp.mobile);
      await expect(nav.getByRole("link", { name: "Clientes e empresas" })).toBeVisible();
      await expect(nav.getByRole("link", { name: "Recebíveis" })).toBeVisible();
      await expandGroup(page, "Veículos");
      for (const name of ["Estoque", "Vendas", "Locações", "Despesas"]) {
        await expect(nav.getByRole("link", { name, exact: true })).toBeVisible();
      }
      await expandGroup(page, "Configurações");
      await expect(nav.getByRole("link", { name: "Integrações" })).toBeVisible();
      for (const hidden of [
        "Gestão de Imóveis",
        "Telemedicina",
        "Assistência",
        "Equipe comercial",
        "Comissões",
        "Produtos",
        "Plataforma Yatta",
        "Fábrica de tenants",
        "Suporte Yatta",
        "Faturamento SaaS",
      ]) {
        await expect(nav.getByRole("link", { name: hidden })).toHaveCount(0);
      }
      await screenshot(page, testInfo, `03-menu-${vp.name}`);

      await nav.getByRole("link", { name: "Vendas", exact: true }).click();
      await expect(page).toHaveURL(/\/vendas-veiculos$/);
      await expect(
        page.getByRole("heading", { name: "Vendas de veículos", level: 1 }),
      ).toBeVisible();
      if (vp.mobile) {
        await expect(page.locator(".sidebar")).not.toHaveClass(/sidebar-open/);
      }
    });

    test("área interna da Yatta fica fechada para o parceiro", async ({ page }) => {
      for (const route of ["/yatta", "/yatta/fabrica", "/yatta/suporte", "/yatta/faturamento"]) {
        await page.goto(route);
        await expect(page).toHaveURL(/\/$/);
      }
    });

    test("o topo mostra o nome das telas novas", async ({ page }) => {
      const routes = [
        ["/estoque", "Estoque de veículos"],
        ["/cobrancas/operacoes", "Operações de cobrança"],
        ["/operacoes/nova?tipo=vehicle-sale", "Nova operação · Venda de veículo"],
        ["/operacoes/nova?tipo=vehicle-rental", "Nova operação · Locação de veículo"],
        ["/operacoes/nova?tipo=vehicle", "Nova operação · Cadastro de veículo"],
        ["/operacoes/nova?tipo=expense", "Nova operação · Despesa de ativo"],
      ] as const;
      for (const [route, title] of routes) {
        await page.goto(route);
        await expect(page.locator(".topbar h1")).toHaveText(title);
        await expect(page).toHaveTitle(`${title} · Celomar`);
      }
    });

    test("rotas de imóveis ficam bloqueadas para o Celomar", async ({ page }) => {
      for (const route of ["/locacoes-imoveis", "/operacoes/nova?tipo=property-lease"]) {
        await page.goto(route);
        await expect(page).toHaveURL(/\/$/);
      }
    });
  });
}
