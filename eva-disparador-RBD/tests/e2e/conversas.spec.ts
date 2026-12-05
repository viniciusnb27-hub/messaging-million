import { expect, test } from "./network-guard";
import { asDiretoria } from "./diretoria-fixture";

// Conversas (Comercial): filtros recolhidos no botão "Filtrar", telefone mascarado, status em
// português, conversa abre no painel e sem as falhas técnicas. Dados sintéticos.
test.use({ bypassCSP: true });

for (const width of [375, 1440]) {
  test(`Conversas em ${width}px: filtros, máscara e painel`, async ({ page }, testInfo) => {
    test.skip(testInfo.project.name !== "desktop-chromium", "Tamanho definido aqui.");
    await page.setViewportSize({ width, height: 900 });
    await asDiretoria(page);
    await page.goto("/logs");
    await expect(page.getByRole("heading", { name: /^Conversas$/ }).first()).toBeVisible({
      timeout: 30_000,
    });

    // Filtros começam recolhidos; o botão abre período, status, agente e chip.
    await expect(page.getByText(/^Status da conversa$/)).toHaveCount(0);
    await page.getByRole("button", { name: /^Filtrar/ }).click();
    for (const label of ["Período", "Status da conversa", "Agente", "Chip"]) {
      await expect(page.getByText(new RegExp(`^${label}$`)).first()).toBeVisible();
    }

    // Telefone mascarado e nada de falhas técnicas nesta tela.
    await expect(page.getByText("5541999990001")).toHaveCount(0);
    await expect(
      page
        .getByText(/•••••-0001/)
        .locator("visible=true")
        .first(),
    ).toBeVisible();
    await expect(page.getByText(/últimas 24 horas/)).toHaveCount(0);
    await expect(page.getByText("Em andamento").locator("visible=true").first()).toBeVisible();

    // Clique abre a conversa com atalhos para o Inbox e a ficha do lead.
    await page
      .getByRole("button", { name: /Abrir conversa de Contato de teste/ })
      .locator("visible=true")
      .first()
      .click();
    await expect(page.getByRole("link", { name: "Abrir no Inbox" })).toBeVisible();
    await expect(page.getByRole("link", { name: "Ver ficha do contato" })).toHaveAttribute(
      "href",
      "/crm?lead=ld1",
    );

    const overflow = await page.evaluate(
      () => document.documentElement.scrollWidth - document.documentElement.clientWidth,
    );
    expect(overflow).toBeLessThanOrEqual(0);
  });
}
