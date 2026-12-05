import { expect, test } from "./network-guard";
import {
  asSeller,
  MOTIVO_TELAS_PENDENTES,
  VENDER_TELAS_PRONTAS,
  VIEWPORTS,
  type SellerOptions,
} from "./vender-fixture";
import { MOCK_LEAD_ID } from "../../src/components/eva/vender/mock";
import { NEXT_ACTION_PRESETS, VENDER_ROUTES } from "../../src/lib/eva/vender/contract";

// Jornada do vendedor no modo "Eva Vende": Hoje, cockpit, proposta, próxima ação, devolver à IA.
// Dados sintéticos (mock.ts); nada sai da máquina. Roda em 375 e 1440 px.
test.use({ bypassCSP: true });
test.skip(!VENDER_TELAS_PRONTAS, MOTIVO_TELAS_PENDENTES);

for (const viewport of VIEWPORTS) {
  test.describe(`modo vendedor em ${viewport.width}px`, () => {
    test.beforeEach(async ({ page }, testInfo) => {
      test.skip(
        testInfo.project.name !== "desktop-chromium",
        "O tamanho da tela é definido aqui, uma vez.",
      );
      await page.setViewportSize({ width: viewport.width, height: viewport.height });
    });

    // (a) Hoje → cockpit → proposta MobiMedical enviada → próxima ação em 1 toque
    test("Hoje, cockpit, proposta MobiMedical enviada e próxima ação em 1 toque", async ({
      page,
    }) => {
      const options: SellerOptions = { calls: [] };
      await asSeller(page, options);
      await page.goto(VENDER_ROUTES.home);

      // Hoje mostra o lead transferido pela IA com a razão em uma frase.
      const card = page.getByRole("article").filter({ hasText: "Ana Souza" }).first();
      await expect(card).toBeVisible({ timeout: 30_000 });
      await expect(card.getByText("A IA passou a conversa para você")).toBeVisible();

      // 1 toque abre o cockpit, com o resumo da IA fixo no topo.
      await card
        .getByRole("link", { name: /Responder|Abrir/ })
        .first()
        .click();
      await expect(page).toHaveURL(new RegExp(`${VENDER_ROUTES.lead(MOCK_LEAD_ID)}`));
      await expect(page.getByRole("region", { name: /Resumo da IA/ })).toBeVisible();

      // Aba Venda: proposta enviada, com a frase de próximo passo e o produto certo.
      await page.getByRole("tab", { name: "Venda" }).click();
      await expect(page.getByText("MobiMedical").first()).toBeVisible();
      await expect(page.getByText("Enviada").first()).toBeVisible();
      await expect(
        page.getByText("O cliente aceita e paga pelo portal. Nada a fazer agora."),
      ).toBeVisible();

      // Próxima ação em 1 toque: um preset e pronto, sem digitar data.
      await page.getByRole("button", { name: "Próxima ação" }).click();
      await page.getByRole("button", { name: NEXT_ACTION_PRESETS[1].label }).click();
      await expect
        .poll(() => options.calls?.some((call) => call.name === "eva_seller_set_next_action"))
        .toBe(true);
    });

    // (b) MobiPedidos bloqueado com mensagem clara enquanto sales_enabled=false
    test("MobiPedidos fica bloqueado com mensagem clara enquanto a venda estiver desligada", async ({
      page,
    }) => {
      await asSeller(page, { mobipedidosSalesEnabled: false });
      await page.goto(`${VENDER_ROUTES.lead(MOCK_LEAD_ID)}?aba=venda`);
      const produto = page.getByRole("radio", { name: /MobiPedidos/ });
      await expect(produto).toBeVisible({ timeout: 30_000 });
      await expect(produto).toBeDisabled();
      // O motivo aparece em português, sem código interno nem "undefined".
      const motivo = page.getByText(/venda.*(desligada|não está liberada|ainda não)/i).first();
      await expect(motivo).toBeVisible();
      await expect(page.locator("main")).not.toContainText(/sales_disabled|undefined|null/);
    });

    // (c) devolver à IA pelo formulário, sem window.prompt
    test("devolver à IA abre formulário e não usa window.prompt", async ({ page }) => {
      const options: SellerOptions = { calls: [] };
      await asSeller(page, options);
      const dialogos: string[] = [];
      page.on("dialog", async (dialog) => {
        dialogos.push(`${dialog.type()}: ${dialog.message()}`);
        await dialog.dismiss();
      });
      await page.goto(VENDER_ROUTES.lead(MOCK_LEAD_ID));
      await page.getByRole("button", { name: "Devolver à IA" }).click();

      // Formulário de 3 campos, cada um com rótulo.
      const formulario = page.getByRole("dialog").or(page.getByRole("form")).first();
      await expect(formulario).toBeVisible();
      await expect(formulario.getByRole("textbox")).toHaveCount(3);
      for (const campo of await formulario.getByRole("textbox").all())
        await expect(campo).toHaveAccessibleName(/.+/);
      expect(dialogos).toEqual([]);
    });
  });
}
