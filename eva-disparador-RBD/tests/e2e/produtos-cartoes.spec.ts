import { expect, test } from "./network-guard";
import { RPC_FIXTURES, asDiretoria } from "./diretoria-fixture";

// Produtos em cartões, no celular (375px) e no desktop (1440px), com dados sintéticos.
test.use({ bypassCSP: true });

const VIEWPORTS = [
  { name: "celular", width: 375, height: 812 },
  { name: "desktop", width: 1440, height: 900 },
];

const PRODUTOS = [
  ["mobimedical", "MobiMedical"],
  ["mobipedidos", "MobiPedidos"],
  ["freemobi", "FreeMobi"],
  ["cruzeiro_life", "Cruzeiro Life"],
  ["academy", "Academy"],
];

async function semRolagemLateral(page: import("@playwright/test").Page) {
  const overflow = await page.evaluate(
    () => document.documentElement.scrollWidth - document.documentElement.clientWidth,
  );
  expect(overflow, "rolagem lateral da página").toBeLessThanOrEqual(0);
}

for (const viewport of VIEWPORTS) {
  test.describe(`Produtos em ${viewport.width}px (${viewport.name})`, () => {
    test.beforeEach(async ({ page }, testInfo) => {
      test.skip(
        testInfo.project.name !== "desktop-chromium",
        "O tamanho da tela é definido aqui, uma vez.",
      );
      RPC_FIXTURES.eva_product_by_code = { id: "p1", code: "MOBIMEDICAL", status: "active" };
      RPC_FIXTURES.eva_franchise_lsx_references = { references: [] };
      await page.setViewportSize({ width: viewport.width, height: viewport.height });
      await asDiretoria(page);
    });

    test("a grade mostra os cinco produtos com status e sem os textos antigos", async ({
      page,
    }) => {
      const errors: string[] = [];
      page.on("pageerror", (error) => errors.push(error.message));
      await page.goto("/produtos");
      await expect(page.getByRole("heading", { name: "Produtos", exact: true })).toBeVisible({
        timeout: 30_000,
      });
      for (const [code, nome] of PRODUTOS) {
        const cartao = page.getByTestId(`produto-${code}`);
        await expect(cartao).toBeVisible();
        await expect(cartao).toContainText(nome);
        await expect(cartao).toContainText("Ativo");
      }
      for (const removido of [
        "O que esta tela mostra",
        "Empresa selecionada",
        "Seu acesso",
        "Clientes e pacientes",
      ]) {
        await expect(page.getByText(removido)).toHaveCount(0);
      }
      await semRolagemLateral(page);
      expect(errors).toEqual([]);
    });

    test("o cartão abre a página do produto com Comercial, Financeiro e Produto", async ({
      page,
    }) => {
      await page.goto("/produtos");
      await page.getByTestId("produto-mobimedical").click();
      await expect(page).toHaveURL(/\/produtos\/mobimedical$/);
      for (const bloco of ["Comercial", "Financeiro", "Produto"]) {
        await expect(page.getByRole("heading", { name: bloco, exact: true })).toBeVisible();
      }
      for (const ajuste of ["planos", "degustacao", "cortesia", "lsx", "imposto", "clinica"]) {
        await expect(page.getByTestId(`ajuste-${ajuste}`)).toBeVisible();
      }
      await semRolagemLateral(page);
    });

    test("a chave na URL abre o produto e o ajuste LSX só lê, com atalho para Integrações", async ({
      page,
    }) => {
      await page.goto("/produtos?produto=mobimedical");
      await expect(page.getByTestId("ajuste-lsx")).toBeVisible({ timeout: 30_000 });
      await page.getByTestId("ajuste-lsx").click();
      await expect(page).toHaveURL(/ajuste=lsx/);
      await expect(page.getByTestId("editor-lsx")).toBeVisible();
      await expect(page.getByText("Referência LSX por vida").first()).toBeVisible();
      await expect(
        page.getByRole("link", { name: /Ajustar em Integrações → LSX/ }),
      ).toHaveAttribute("href", "/integracoes?i=lsx");
      await expect(page.getByRole("button", { name: /Registrar R\$ 6,90/ })).toHaveCount(0);
      await expect(page.getByRole("button", { name: "Registrar faixa" })).toHaveCount(0);
      await semRolagemLateral(page);
    });

    test("o Academy leva os ajustes de cursos para dentro do produto", async ({ page }) => {
      await page.goto("/produtos/academy");
      await expect(page.getByTestId("ajuste-academy")).toBeVisible({ timeout: 30_000 });
      await page.getByTestId("ajuste-academy").click();
      await expect(page.getByTestId("editor-academy")).toBeVisible();
      await semRolagemLateral(page);
    });
  });
}
