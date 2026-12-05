import { expect, test } from "./network-guard";
import { asDiretoria } from "./diretoria-fixture";

// Tela Agentes (/fluxos?aba=agentes) com dados sintéticos: cartões, agente aposentado escondido, detalhe
// editável e sem rolagem lateral em 375px e 1440px.
test.use({ bypassCSP: true });

const AGENTS = [
  {
    id: "a1",
    name: "Sofia",
    type: "receptive",
    status: "active",
    agent_config: { product_service_description: "Atende pacientes da MobiMedical" },
    agent_devices: [{ lifecycle: "active" }],
  },
  {
    id: "a2",
    name: "Caio",
    type: "prospecting",
    status: "paused",
    agent_config: { product_service_description: "Vende o plano de consultas" },
    agent_devices: [],
  },
  {
    id: "a3",
    name: "Miguel",
    type: "receptive",
    status: "inactive",
    agent_config: null,
    agent_devices: [],
  },
];

for (const viewport of [
  { name: "celular", width: 375, height: 812 },
  { name: "desktop", width: 1440, height: 900 },
]) {
  test(`Agentes em ${viewport.width}px (${viewport.name})`, async ({ page }, testInfo) => {
    test.skip(testInfo.project.name !== "desktop-chromium", "Tamanho definido aqui.");
    await page.setViewportSize({ width: viewport.width, height: viewport.height });
    await asDiretoria(page);
    await page.route("**/rest/v1/agents**", (route) => {
      const url = route.request().url();
      if (url.includes("id=eq.a1")) {
        return route.fulfill({
          status: 200,
          contentType: "application/json",
          body: JSON.stringify({ ...AGENTS[0], prompt_compiled: "Fale com educação." }),
        });
      }
      return route.fulfill({
        status: 200,
        contentType: "application/json",
        body: JSON.stringify(AGENTS),
      });
    });
    await page.goto("/fluxos?aba=agentes");
    await expect(page.getByRole("heading", { name: "Agentes" }).first()).toBeVisible({
      timeout: 30_000,
    });
    // A aba Agentes de /fluxos mostra agentes reais e robôs; os dois agentes são os de "Agente · ...".
    const cartoes = page.getByTestId("agente-unificado-card");
    await expect(cartoes.filter({ hasText: "Agente ·" })).toHaveCount(2);
    // O seletor "Agente" do painel também mostra o nome do agente escolhido: procurar só nos cartões.
    await expect(cartoes.filter({ hasText: "Sofia" })).toBeVisible();
    await expect(cartoes.filter({ hasText: "Caio" })).toBeVisible();
    await expect(page.getByText("Miguel")).toHaveCount(0);
    await expect(page.getByText("Atendimento").first()).toBeVisible();
    await expect(page.getByText("Ligado").first()).toBeVisible();
    await expect(page.getByText(/legados|RETIRED|not implemented/i)).toHaveCount(0);

    await cartoes.filter({ hasText: "Sofia" }).click();
    await expect(page).toHaveURL(/agente=a1/);
    await expect(page.getByTestId("agent-detail")).toBeVisible();
    await expect(page.getByLabel("Nome")).toHaveValue("Sofia");
    await expect(page.getByLabel("Instruções do agente")).toHaveValue("Fale com educação.");
    await expect(
      page.getByTestId("agent-detail").getByRole("button", { name: "Salvar", exact: true }),
    ).toBeVisible();

    const overflow = await page.evaluate(
      () => document.documentElement.scrollWidth - document.documentElement.clientWidth,
    );
    expect(overflow, "rolagem lateral").toBeLessThanOrEqual(0);
  });
}
