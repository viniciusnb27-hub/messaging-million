import { expect, test } from "./network-guard";
import { asDiretoria } from "./diretoria-fixture";

const FIRST_TEXT = ["lead_no_reply", "1"].join(".");

// Agentes e robôs juntos (/fluxos?aba=agentes), com dados sintéticos: cartões, editor de robô com
// texto já preenchido, versões e sem rolagem lateral em 375px e 1440px.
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
    id: "a3",
    name: "Miguel",
    type: "receptive",
    status: "inactive",
    agent_config: null,
    agent_devices: [],
  },
];

const OVERVIEW = {
  voice_flag: false,
  robots: [
    { key: "followup", enabled: false, conversations_today: 4, runtime: {} },
    { key: "cobranca", enabled: true, conversations_today: 2, runtime: {} },
    { key: "pos_consulta", enabled: false, runtime: {} },
    { key: "conciliacao", enabled: false, runtime: {} },
    { key: "humano_b2b", enabled: null, conversations_today: 1, runtime: {} },
  ],
  agents: [
    { id: "a1", conversations_today: 7, sales_today: 2, ai_cost_cents_today: 150, runtime: {} },
  ],
};

const FOLLOWUP = {
  robot: "followup",
  enabled: false,
  texts: [
    {
      key: FIRST_TEXT,
      body: "Oi{{nome}}! Ficou alguma dúvida sobre a MobiMedical?",
      custom: false,
    },
    { key: "payment_abandoned.1", body: "Seu link de pagamento: {{link}}", custom: true },
  ],
  settings: { business_start: "09:00", business_end: "19:00", max_per_chip_day: 30 },
  runtime: {},
  versions: [
    { version: 2, note: "ajuste", created_at: "2026-10-28T12:00:00Z" },
    { version: 1, note: "Texto original", created_at: "2026-10-27T12:00:00Z" },
  ],
};

const json = (body: unknown) => ({
  status: 200,
  contentType: "application/json",
  body: JSON.stringify(body),
});

for (const viewport of [
  { name: "celular", width: 375, height: 812 },
  { name: "desktop", width: 1440, height: 900 },
]) {
  test(`Agentes e robôs juntos em ${viewport.width}px (${viewport.name})`, async ({
    page,
  }, testInfo) => {
    test.skip(testInfo.project.name !== "desktop-chromium", "Tamanho definido aqui.");
    await page.setViewportSize({ width: viewport.width, height: viewport.height });
    await asDiretoria(page);
    await page.route("**/rest/v1/agents**", (route) => route.fulfill(json(AGENTS)));
    await page.route("**/rest/v1/rpc/eva_agentes_unificados_overview", (route) =>
      route.fulfill(json(OVERVIEW)),
    );
    await page.route("**/rest/v1/rpc/eva_supervisor_resumo", (route) =>
      route.fulfill(
        json({ ligado: true, checagens_hoje: 24, problemas_abertos: 3, corrigidos: 2 }),
      ),
    );
    await page.route("**/rest/v1/rpc/eva_robot_get", (route) => route.fulfill(json(FOLLOWUP)));

    await page.goto("/fluxos?aba=agentes");
    await expect(page.getByTestId("agente-unificado-card").first()).toBeVisible({
      timeout: 30_000,
    });
    // 1 agente real (o aposentado some) + 6 robôs
    await expect(page.getByTestId("agente-unificado-card")).toHaveCount(7);
    await expect(
      page.getByTestId("agente-unificado-card").filter({ hasText: "Sofia" }),
    ).toHaveCount(1);
    await expect(page.getByText("Miguel")).toHaveCount(0);
    for (const nome of [
      "Follow-up",
      "Cobrança (régua)",
      "Pós-consulta",
      "Conciliação",
      "Humano B2B",
      "Supervisor",
    ]) {
      await expect(page.getByTestId("agente-unificado-card").filter({ hasText: nome })).toHaveCount(
        1,
      );
    }
    await expect(
      page.getByTestId("agente-unificado-card").filter({ hasText: "Sempre ativo" }),
    ).toHaveCount(1);
    await expect(page.getByText(/Funil|workflow|provider/i)).toHaveCount(0);

    const overview = await page.evaluate(
      () => document.documentElement.scrollWidth - document.documentElement.clientWidth,
    );
    expect(overview, "rolagem lateral na lista").toBeLessThanOrEqual(0);

    await page.getByTestId("agente-unificado-card").filter({ hasText: "Follow-up" }).click();
    await expect(page).toHaveURL(/agente=followup/);
    await expect(page.getByTestId("robo-editor")).toBeVisible();
    await expect(page.getByLabel(/Lead sem resposta, passo 1/)).toHaveValue(
      "Oi{{nome}}! Ficou alguma dúvida sobre a MobiMedical?",
    );
    await expect(page.getByLabel("Começa às")).toHaveValue("09:00");
    await expect(page.getByTestId("versoes")).toBeVisible();
    await expect(page.getByRole("button", { name: "Salvar" })).toBeVisible();

    const editor = await page.evaluate(
      () => document.documentElement.scrollWidth - document.documentElement.clientWidth,
    );
    expect(editor, "rolagem lateral no editor").toBeLessThanOrEqual(0);
  });
}
