import { expect, test } from "@playwright/test";
import {
  ENGLISH_CODE,
  expectNoHorizontalScroll,
  mainText,
  onlyForCelomar,
  screenshot,
  viewports,
} from "./celomar-helpers";

onlyForCelomar();

const listings = [
  { route: "/clientes", title: "Clientes", slug: "clientes" },
  { route: "/patrimonio", title: "Patrimônio", slug: "patrimonio" },
  { route: "/vendas-veiculos", title: "Vendas de veículos", slug: "vendas-veiculos" },
  { route: "/locacoes-veiculos", title: "Locações de veículos", slug: "locacoes-veiculos" },
  { route: "/despesas-ativos", title: "Despesas dos veículos", slug: "despesas" },
  { route: "/recebiveis", title: "Recebíveis", slug: "recebiveis" },
  { route: "/contratos", title: "Contratos", slug: "contratos" },
  { route: "/financeiro", title: "Financeiro", slug: "financeiro" },
  { route: "/integracoes", title: "Integrações", slug: "integracoes" },
  { route: "/configuracoes", title: "Configurações", slug: "configuracoes" },
] as const;

/** Conteúdo de outro cliente (Cruzeiro Life: funeral, telemedicina, famílias). */
const OTHER_TENANT = /Cruzeiro Life|funer[aá]|Telemedicina|Fam[ií]lia/i;

for (const vp of viewports) {
  test.describe(`listagens do Celomar · ${vp.name}`, () => {
    test.use({ viewport: vp.viewport, isMobile: vp.mobile, hasTouch: vp.mobile });

    for (const listing of listings) {
      test(`${listing.route} está em português, sem códigos em inglês nem textos de outro cliente`, async ({
        page,
      }, testInfo) => {
        await page.goto(listing.route);
        await expect(page.getByRole("heading", { name: listing.title, level: 1 })).toBeVisible();
        await expect(
          page.locator(".detail-skeleton, .table-skeleton, .dashboard-skeleton"),
        ).toHaveCount(0);
        await screenshot(page, testInfo, `40-lista-${listing.slug}-${vp.name}`);
        const text = await mainText(page);
        expect.soft(text.match(ENGLISH_CODE)?.[0], "código interno visível").toBeUndefined();
        expect
          .soft(text.match(OTHER_TENANT)?.[0], "conteúdo de outro cliente visível")
          .toBeUndefined();
        await expectNoHorizontalScroll(page);
      });
    }
  });
}
