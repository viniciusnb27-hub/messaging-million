import { expect, test, type Page } from "@playwright/test";

/**
 * Separação de conteúdo entre os dois clientes do mesmo código (modo mock).
 *
 * - Cruzeiro do Sul (luto-cruzeiro, suíte padrão): nada de veículos nem do Celomar.
 * - Celomar (E2E_TENANT=celomar-patrimonio, VITE_TENANT_PROFILE=celomar): nada de
 *   planos funerários, telemedicina, famílias ou dependentes da Cruzeiro.
 *
 * Percorre Início, Clientes, Contratos, Financeiro, Recebíveis, Operações de
 * cobrança, Notificações (régua), Importações, Integrações, Configurações, a
 * segunda via pública e o menu lateral com todos os grupos abertos, e falha se
 * algum termo do outro cliente aparecer no texto visível da página ou no título
 * da aba. Também confere que o conteúdo próprio de cada cliente continua lá.
 */

const CELOMAR = "celomar-patrimonio";
const isCelomarRun = process.env.E2E_TENANT === CELOMAR;
const profile = (process.env.VITE_TENANT_PROFILE ?? "cruzeiro").trim().toLowerCase();
const isCruzeiroRun = !isCelomarRun && profile === "cruzeiro";

const pages = [
  { name: "Início", path: "/" },
  { name: "Clientes", path: "/clientes" },
  { name: "Contratos", path: "/contratos" },
  { name: "Financeiro", path: "/financeiro" },
  { name: "Recebíveis", path: "/recebiveis" },
  { name: "Operações de cobrança", path: "/cobrancas/operacoes" },
  { name: "Notificações", path: "/notificacoes" },
  { name: "Importações", path: "/importacoes" },
  { name: "Integrações", path: "/integracoes" },
  { name: "Configurações", path: "/configuracoes" },
] as const;

/** Termos de veículos e do Celomar que a Cruzeiro do Sul não pode ver. */
const forbiddenForCruzeiro: Array<[string, RegExp]> = [
  ["veículo", /ve[ií]culos?/i],
  ["Celomar", /celomar/i],
  ["placa", /\bplacas?\b/i],
  ["locação de veículo", /loca[çc][ãa]o de ve[ií]culo/i],
  ["Estoque", /\bestoques?\b/i],
  ["motorista", /motoristas?/i],
  ["multa de trânsito", /multa de tr[âa]nsito/i],
  ["modelo de carro", /\b(onix|kwid|argo|hb20)\b/i],
  ["aluguel semanal", /aluguel semanal/i],
  ["parcelas de venda", /parcelas de venda/i],
];

/** Termos da Cruzeiro do Sul que o Celomar não pode ver. */
const forbiddenForCelomar: Array<[string, RegExp]> = [
  ["funeral", /funera(l|is)/i],
  ["funerário", /funer[áa]ri[oa]s?/i],
  ["telemedicina", /telemedicina/i],
  ["Cruzeiro", /cruzeiro/i],
  ["família", /fam[íi]lias?/i],
  ["dependente", /dependentes?/i],
  ["Luto", /\bluto\b/i],
];

async function openAllMenuGroups(page: Page) {
  const nav = page.getByRole("navigation", { name: "Navegação principal" });
  await expect(nav).toBeVisible();
  const toggles = nav.locator("button[aria-expanded]");
  const count = await toggles.count();
  for (let index = 0; index < count; index += 1) {
    const toggle = toggles.nth(index);
    if ((await toggle.getAttribute("aria-expanded")) !== "true") await toggle.click();
    await expect(toggle).toHaveAttribute("aria-expanded", "true");
  }
  return nav;
}

function leaks(text: string, forbidden: Array<[string, RegExp]>) {
  return forbidden
    .map(([label, pattern]) => {
      const match = text.match(pattern);
      if (!match || match.index === undefined) return undefined;
      const start = Math.max(0, match.index - 60);
      const excerpt = text.slice(start, match.index + match[0].length + 60).replace(/\s+/g, " ");
      return `"${label}" em: …${excerpt}…`;
    })
    .filter((item): item is string => Boolean(item));
}

async function openPage(page: Page, path: string) {
  await page.goto(path);
  await expect(page.locator("main")).toBeVisible();
  // Espera os dados mock carregarem antes de ler o texto.
  await expect(page.locator('main [role="status"][aria-label^="Carregando"]')).toHaveCount(0);
  await expect(page.locator("main .skeleton")).toHaveCount(0);
}

async function pageText(page: Page) {
  return `${await page.title()}\n${await page.locator("body").innerText()}`;
}

/** Segunda via pública: CPF, código de demonstração e lista de parcelas. */
async function openSecondCopyList(page: Page) {
  await page.goto("/segunda-via");
  await expect(page.getByRole("heading", { name: "Consulte suas parcelas" })).toBeVisible();
  await page.getByLabel("CPF ou CNPJ").fill("52998224725");
  await page.getByRole("button", { name: /Receber código/ }).click();
  await expect(page.getByRole("heading", { name: "Digite o código" })).toBeVisible();
  await page.getByLabel("Código de segurança").fill("123456");
  await page.getByRole("button", { name: "Acessar parcelas" }).click();
  await expect(page.getByRole("heading", { name: "Escolha uma parcela" })).toBeVisible();
}

/** Abre a prévia do primeiro passo de cada régua e devolve os textos das mensagens. */
async function cadencePreviews(page: Page) {
  await openPage(page, "/notificacoes");
  const card = page.locator("#regua-de-cobranca");
  await expect(card).toBeVisible();
  const previewButtons = card.getByRole("button", { name: "Ver mensagem" });
  await expect(previewButtons.first()).toBeVisible();
  const preview = card.locator(".collection-preview");
  const texts: string[] = [];
  // Primeiro passo de cada régua (parcelas e semanal).
  for (const index of [0, (await previewButtons.count()) - 1]) {
    await previewButtons.nth(index).click();
    await expect(preview).toBeVisible();
    texts.push(await preview.innerText());
  }
  return texts.join("\n");
}

function isolationSuite(
  title: string,
  forbidden: Array<[string, RegExp]>,
  previewForbidden: Array<[string, RegExp]> = forbidden,
) {
  test.describe(title, () => {
    for (const target of pages) {
      test(`${target.name} não mostra conteúdo do outro cliente`, async ({ page }) => {
        await openPage(page, target.path);
        expect(leaks(await pageText(page), forbidden), `${target.name} (${target.path})`).toEqual(
          [],
        );
      });
    }

    test("menu com todos os grupos abertos não mostra conteúdo do outro cliente", async ({
      page,
    }) => {
      await page.goto("/");
      const nav = await openAllMenuGroups(page);
      const text = await nav.innerText();
      expect(text.trim().length).toBeGreaterThan(0);
      expect(leaks(text, forbidden), "menu lateral").toEqual([]);
    });

    test("segunda via pública não mostra conteúdo do outro cliente", async ({ page }) => {
      await page.goto("/segunda-via");
      await expect(page.getByRole("heading", { name: "Consulte suas parcelas" })).toBeVisible();
      expect(leaks(await pageText(page), forbidden), "segunda via (CPF)").toEqual([]);
      await openSecondCopyList(page);
      expect(leaks(await pageText(page), forbidden), "segunda via (parcelas)").toEqual([]);
    });

    test("prévia da régua de cobrança não mostra o nome do outro cliente", async ({ page }) => {
      const previews = await cadencePreviews(page);
      expect(leaks(previews, previewForbidden), "prévia da régua").toEqual([]);
    });
  });
}

test.describe("separação de conteúdo entre tenants", () => {
  test.describe("Cruzeiro do Sul (luto-cruzeiro)", () => {
    test.skip(!isCruzeiroRun, "Suíte padrão: tenant luto-cruzeiro, perfil cruzeiro.");
    // A mensagem semanal (locação de imóveis) fala em "aluguel semanal"; na
    // prévia vale a regra de não citar veículos nem o Celomar.
    isolationSuite(
      "sem veículos nem Celomar",
      forbiddenForCruzeiro,
      forbiddenForCruzeiro.filter(([label]) => label !== "aluguel semanal"),
    );

    test.describe("conteúdo próprio continua visível", () => {
      test("menu mostra telemedicina e assistência", async ({ page }) => {
        await page.goto("/");
        const nav = await openAllMenuGroups(page);
        await expect(nav.getByRole("link", { name: "Telemedicina" })).toBeVisible();
        await expect(nav.getByRole("link", { name: "Assistência" })).toBeVisible();
      });

      test("clientes mostram famílias com funeral e telemedicina", async ({ page }) => {
        await openPage(page, "/clientes");
        const main = page.locator("main");
        await expect(main.getByText("Base de famílias e clientes")).toBeVisible();
        await expect(main.getByRole("columnheader", { name: "Funeral" })).toBeVisible();
        await expect(main.getByRole("columnheader", { name: "Telemedicina" })).toBeVisible();
      });

      test("contratos e financeiro mostram planos funerários e telemedicina", async ({ page }) => {
        await openPage(page, "/contratos");
        await expect(page.locator("main").getByText("Plano funerário").first()).toBeVisible();
        await openPage(page, "/financeiro");
        await expect(
          page.locator("main").getByText("Funeral + Telemedicina").first(),
        ).toBeVisible();
      });

      test("assistência funerária e telemedicina abrem pela rota", async ({ page }) => {
        await openPage(page, "/assistencia");
        await expect(page).toHaveTitle(/Assistência funerária/);
        await openPage(page, "/telemedicina");
        await expect(page).toHaveTitle(/Telemedicina/);
      });

      // H31: com o módulo funerário a régua é a das mensalidades do plano,
      // desligada até o dono aprovar e com os textos pendentes do cliente.
      test("régua de cobrança mostra as mensalidades do plano, sem parcelas", async ({ page }) => {
        const previews = await cadencePreviews(page);
        expect(previews).toContain("Texto pendente do cliente");
        expect(previews).not.toMatch(/parcela|ve[ií]culo|aluguel/i);
        const card = page.locator("#regua-de-cobranca");
        await expect(card.getByText("Mensalidades do plano", { exact: true })).toBeVisible();
        await expect(card.getByText("Cobranças semanais", { exact: true })).toHaveCount(0);
      });

      test("segunda via pública lista os planos da Cruzeiro Life", async ({ page }) => {
        await openSecondCopyList(page);
        await expect(page.getByText(/Plano Cruzeiro/).first()).toBeVisible();
      });

      test("operações de cobrança (só veículos) voltam ao início pela URL", async ({ page }) => {
        await page.goto("/cobrancas/operacoes");
        await expect(page).toHaveURL(/\/$/);
        await expect(page.getByText("Veículo (opcional)")).toHaveCount(0);
      });
    });
  });

  test.describe("Celomar (celomar-patrimonio)", () => {
    test.skip(
      !isCelomarRun,
      `Defina E2E_TENANT=${CELOMAR} e VITE_TENANT_PROFILE=celomar no servidor do app.`,
    );
    isolationSuite("sem funeral, telemedicina, famílias nem Cruzeiro", forbiddenForCelomar);

    test.describe("conteúdo de veículos continua visível", () => {
      test("menu mostra estoque e operações de cobrança", async ({ page }) => {
        await page.goto("/");
        const nav = await openAllMenuGroups(page);
        await expect(nav.getByRole("link", { name: "Estoque" })).toBeVisible();
        await expect(nav.getByRole("link", { name: "Operações de cobrança" })).toBeVisible();
      });

      test("régua fala de venda parcelada e aluguel semanal com o nome do Celomar", async ({
        page,
      }) => {
        const previews = await cadencePreviews(page);
        expect(previews).toContain("Celomar");
        const card = page.locator("#regua-de-cobranca");
        await expect(card.getByText("Parcelas de venda", { exact: true })).toBeVisible();
        await expect(card.getByText("Aluguel semanal", { exact: true })).toBeVisible();
      });

      test("operações de cobrança têm veículo e multa de trânsito", async ({ page }) => {
        await openPage(page, "/cobrancas/operacoes");
        const main = page.locator("main");
        await expect(main.getByText("Veículo (opcional)")).toBeVisible();
        await expect(
          main.locator('select[name="category"] option', { hasText: "Multa de trânsito" }),
        ).toHaveCount(1);
      });

      test("importações e recebíveis mostram os dados de veículos", async ({ page }) => {
        await openPage(page, "/importacoes");
        await expect(page.locator("main").getByText("Vendas parceladas de veículos")).toBeVisible();
        await openPage(page, "/recebiveis");
        await expect(
          page
            .locator("main")
            .getByText(/Onix|Kwid/)
            .first(),
        ).toBeVisible();
      });

      test("segunda via pública lista as parcelas de carro", async ({ page }) => {
        await openSecondCopyList(page);
        await expect(page.getByRole("button", { name: /contrato CEL-VD/ }).first()).toBeVisible();
      });
    });
  });
});
