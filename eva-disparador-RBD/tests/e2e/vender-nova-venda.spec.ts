import { expect, test } from "./network-guard";
import {
  asSeller,
  MOTIVO_TELAS_PENDENTES,
  VENDER_TELAS_PRONTAS,
  VIEWPORTS,
} from "./vender-fixture";
import { VENDER_ROUTES } from "../../src/lib/eva/vender/contract";

// (d) Nova venda em 3 passos: WhatsApp, produto e plano, nome e documento. Cria e abre o cockpit.
test.use({ bypassCSP: true });
test.skip(!VENDER_TELAS_PRONTAS, MOTIVO_TELAS_PENDENTES);

for (const viewport of VIEWPORTS) {
  test(`Nova venda em 3 passos em ${viewport.width}px`, async ({ page }, testInfo) => {
    test.skip(
      testInfo.project.name !== "desktop-chromium",
      "O tamanho da tela é definido aqui, uma vez.",
    );
    await page.setViewportSize({ width: viewport.width, height: viewport.height });
    const options = { calls: [] as Array<{ name: string; body: unknown }> };
    await asSeller(page, {
      ...options,
      rpc: {
        eva_vendedor_venda_checar: { duplicate: false },
        eva_vendedor_venda_criar: { leadId: "22222222-2222-4222-8222-222222222222" },
      },
    });
    await page.goto(VENDER_ROUTES.home);
    await page.getByRole("button", { name: "Nova venda" }).click();
    const folha = page.getByRole("dialog", { name: /Nova venda/ });
    await expect(folha).toBeVisible();

    // Passo 1: WhatsApp com máscara.
    await folha.getByLabel("WhatsApp do cliente").fill("41999990000");
    await expect(folha.getByLabel("WhatsApp do cliente")).toHaveValue("(41) 99999-0000");
    await folha.getByRole("button", { name: "Continuar" }).click();

    // Passo 2: produto e plano em chips.
    await folha.getByRole("radio", { name: "MobiMedical" }).click();
    await folha.getByRole("radio", { name: /Individual/ }).click();
    await folha.getByRole("button", { name: "Continuar" }).click();

    // Passo 3: nome e CPF, e cria.
    await folha.getByLabel("Nome").fill("Ana Souza");
    await folha.getByLabel(/CPF/).fill("52998224725");
    await folha.getByRole("button", { name: "Criar venda" }).click();

    // Abre o cockpit na aba Venda; 3 telas curtas, nenhuma a mais.
    await expect(page).toHaveURL(/\/vender\/[^/?]+\?aba=venda/);
  });
}
