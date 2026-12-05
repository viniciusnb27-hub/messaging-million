import { expect, test } from "./network-guard";
import { asDiretoria, EMPRESA, RPC_FIXTURES } from "./diretoria-fixture";

// Financeiro: alíquota com motivo claro e referência LSX só leitura (dados sintéticos).
test.use({ bypassCSP: true });

const TAX = [
  {
    id: "t1",
    version: "simples-anexo-v-20261016",
    taxRegime: "SIMPLES_NACIONAL",
    regimeDetail: "Anexo V, faixa 1",
    rateBps: 1550,
    effectiveFrom: "2026-10-16",
  },
  {
    id: "t0",
    version: "simples-2026-10-01-1550",
    taxRegime: "SIMPLES_NACIONAL",
    regimeDetail: "Anexo V, faixa 1",
    rateBps: 1550,
    effectiveFrom: "2026-10-01",
  },
];
const LSX = [
  {
    id: "l1",
    version: "lsx-20261015-v1",
    tierCode: "UNDER_500",
    minLives: 0,
    maxLives: 499,
    costPerLifeCents: 690,
    effectiveFrom: "2026-10-16",
    effectiveUntil: null,
  },
];

for (const width of [375, 1440]) {
  test(`Revendas: alíquota com motivo e LSX só leitura em ${width}px`, async ({
    page,
  }, testInfo) => {
    test.skip(testInfo.project.name !== "desktop-chromium", "O tamanho é definido aqui.");
    await page.setViewportSize({ width, height: 900 });
    RPC_FIXTURES.eva_revenda_management_summary = { revendas: [] };
    RPC_FIXTURES.eva_franchise_tax_references = { references: TAX };
    RPC_FIXTURES.eva_franchise_lsx_references = { references: LSX };
    await asDiretoria(page);
    let registerCalls = 0;
    await page.route("**/rest/v1/rpc/eva_franchise_tax_reference_register", (route) => {
      registerCalls += 1;
      return route.fulfill({
        status: 409,
        contentType: "application/json",
        body: JSON.stringify({ code: "23505", message: "tax_reference_already_exists" }),
      });
    });
    await page.goto("/gestao/revendas");
    await expect(page.getByText("Imposto de referência da empresa emissora")).toBeVisible({
      timeout: 30_000,
    });
    await expect(page.getByText(/Em vigor:/)).toContainText("15,5%");
    await expect(page.getByText(/Em vigor:/)).toContainText("16/10/2026");

    // LSX: só leitura, com atalho para Integrações → LSX (o cartão do fornecedor).
    await expect(page.getByText("Referência LSX por vida")).toBeVisible();
    await expect(page.getByText("R$ 6,90")).toBeVisible();
    await expect(page.getByRole("button", { name: /Registrar R\$ 6,90/ })).toHaveCount(0);
    await expect(page.getByRole("link", { name: /Ajustar em Integrações → LSX/ })).toHaveAttribute(
      "href",
      "/integracoes?i=lsx",
    );

    // Data repetida (01/10/2026): o motivo aparece sem ir ao servidor.
    await page.getByLabel("Vale a partir de").fill("2026-10-01");
    await page.getByRole("button", { name: "Aprovar alíquota" }).click();
    await expect(page.getByRole("alert")).toContainText(
      "Já existe uma alíquota de 15,5% aprovada com início em 01/10/2026",
    );
    expect(registerCalls).toBe(0);

    // Data nova, mas o servidor recusa por repetição: o motivo também é claro.
    await page.getByLabel("Vale a partir de").fill("2026-11-01");
    await page.getByRole("button", { name: "Aprovar alíquota" }).click();
    await expect(page.getByRole("alert")).toContainText(
      "Já existe uma alíquota aprovada com essa data de início",
    );
    expect(registerCalls).toBe(1);
    await expect(page.getByRole("alert")).not.toContainText("Não foi possível aprovar");

    const overflow = await page.evaluate(
      () => document.documentElement.scrollWidth - document.documentElement.clientWidth,
    );
    expect(overflow).toBeLessThanOrEqual(0);
    void EMPRESA;
  });
}
