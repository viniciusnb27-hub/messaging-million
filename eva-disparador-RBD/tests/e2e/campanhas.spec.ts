import { expect, test, type Page } from "./network-guard";
import { SUPABASE, asDiretoria } from "./diretoria-fixture";

// Campanhas (/campaigns) em 375px e 1440px com dados sintéticos: lista com status em PT-BR,
// abas, arquivar com confirmação e o assistente de 5 passos até a revisão. Nada é disparado:
// as RPCs e tabelas respondem com dados de mentira e o botão de iniciar não é clicado.
test.use({ bypassCSP: true });

const VIEWPORTS = [
  { name: "celular", width: 375, height: 812 },
  { name: "desktop", width: 1440, height: 900 },
];

const json = (body: unknown, status = 200) => ({
  status,
  contentType: "application/json",
  body: JSON.stringify(body),
});

const CAMPAIGNS = [
  {
    id: "camp-run",
    name: "MobiMedical Curitiba com um nome bem comprido para caber no celular",
    status: "running",
    scheduled_at: null,
    created_at: "2026-10-20T12:00:00Z",
    total_contacts: 200,
    error_message: null,
    agents: { name: "Agente 4" },
  },
  {
    id: "camp-paused",
    name: "Teste controlado de vendas v3",
    status: "paused",
    scheduled_at: null,
    created_at: "2026-10-10T12:00:00Z",
    total_contacts: 50,
    error_message: null,
    agents: { name: "Agente 4" },
  },
  {
    id: "camp-done",
    name: "Piloto de julho",
    status: "completed",
    scheduled_at: null,
    created_at: "2026-07-10T12:00:00Z",
    total_contacts: 20,
    error_message: null,
    agents: null,
  },
];

const PREVIEW = {
  campaignId: "camp-new",
  empresaId: "empresa-layout-e2e",
  name: "MobiMedical · 27/10",
  status: "pending",
  approvalStatus: "draft",
  pauseCode: null,
  agent: {
    id: "a4",
    name: "Agente 4",
    status: "active",
    personaName: "Eva",
    companyName: "MobiMedical",
  },
  messages: ["Oi {{nome_contato}}, tudo bem?", "Olá {{nome_contato}}!"],
  contacts: { total: 2, pending: 2, processing: 0, sent: 0, unknown: 0 },
  chips: [
    {
      deviceId: "d1",
      name: "Chip 01",
      phoneNumber: null,
      status: "connected",
      provider: "uazapi",
      connected: true,
      assigned: true,
      stage: null,
      sends: true,
      dailyLimit: 200,
      sentToday: 0,
      remainingToday: 200,
      replyScope: { kind: "receptive", scopeId: "s1", expiresAt: "2027-01-01T03:00:00.000Z" },
    },
  ],
  sendingChips: 1,
  intervalSeconds: 90,
  paceSeconds: 90,
  dailyCapacity: 200,
  remainingToday: 200,
  window: { start: "09:00", end: "18:00", weekdays: [1, 2, 3, 4, 5], openNow: true },
  scheduledAt: null,
  optOut: { total: 0, last24h: 0, previous24h: 0, limit: 2 },
  effects: { whatsappAllowed: true, replyAllowed: true, whatsappMode: "allowlist" },
  lastLaunch: null,
  checks: [],
  blocked: false,
  ownerCanLaunch: true,
  generatedAt: "2026-10-27T12:00:00Z",
};

async function withCampaigns(page: Page, calls: string[]) {
  await asDiretoria(page);
  // Rotas registradas depois têm prioridade sobre as do acesso sintético da Diretoria.
  await page.route(`${SUPABASE}/rest/v1/**`, async (route) => {
    const request = route.request();
    const url = request.url();
    const method = request.method();
    if (url.includes("/rest/v1/rpc/")) {
      const fn = /\/rpc\/([a-z0-9_]+)/.exec(url)?.[1] ?? "";
      calls.push(fn);
      if (fn === "eva_blast_campaign_metrics")
        return route.fulfill(
          json([
            { campaign_id: "camp-run", sent: 120, replies: 18, closed_customers: 3 },
            { campaign_id: "camp-done", sent: 20, replies: 4, closed_customers: 1 },
          ]),
        );
      if (fn === "eva_campaign_archive") return route.fulfill(json({ replayed: false }));
      if (fn === "eva_campaign_launch_preview") return route.fulfill(json(PREVIEW));
      if (fn === "eva_campaign_audience_summary")
        return route.fulfill(
          json({ total: 2, pending: 2, blocked: 0, ready: 2, sent: 0, replied: 0 }),
        );
      if (fn === "eva_campaign_launch") throw new Error("o teste nunca inicia campanha");
      return route.fallback();
    }
    if (url.includes("/rest/v1/blast_campaigns")) {
      if (method === "POST") {
        calls.push("insert:blast_campaigns");
        return route.fulfill(json({ id: "camp-new" }, 201));
      }
      return route.fulfill(json(CAMPAIGNS));
    }
    if (url.includes("/rest/v1/blast_contacts") && method === "POST") {
      calls.push("insert:blast_contacts");
      return route.fulfill({ status: 201, body: "" });
    }
    if (url.includes("/rest/v1/email_campaigns")) return route.fulfill(json([]));
    if (url.includes("/rest/v1/agents"))
      return route.fulfill(
        json([
          {
            id: "a4",
            name: "Agente 4",
            status: "active",
            pipelines: { product_key: "MOBIMEDICAL", name: "Comercial MobiMedical" },
            agent_config: {
              first_prospecting_message: "Oi {{nome_contato}}, tudo bem?",
              prospecting_messages: ["Oi {{nome_contato}}, tudo bem?", "Olá {{nome_contato}}!"],
              agent_persona_name: "Eva",
              company_name: "MobiMedical",
            },
            agent_devices: [
              {
                lifecycle: "active",
                daily_limit: 200,
                devices: { id: "d1", name: "Chip 01", status: "connected" },
              },
            ],
          },
        ]),
      );
    return route.fallback();
  });
}

async function noSideScroll(page: Page, where: string) {
  const overflow = await page.evaluate(
    () => document.documentElement.scrollWidth - document.documentElement.clientWidth,
  );
  expect(overflow, `rolagem lateral em ${where}`).toBeLessThanOrEqual(0);
}

for (const viewport of VIEWPORTS) {
  test(`Campanhas: lista e arquivar em ${viewport.width}px (${viewport.name})`, async ({
    page,
  }, testInfo) => {
    test.skip(testInfo.project.name !== "desktop-chromium", "O tamanho é definido aqui.");
    await page.setViewportSize({ width: viewport.width, height: viewport.height });
    const calls: string[] = [];
    await withCampaigns(page, calls);
    await page.goto("/campaigns");
    await expect(page.getByRole("heading", { name: "Campanhas" }).first()).toBeVisible({
      timeout: 30_000,
    });
    await expect(page.getByRole("button", { name: /Nova campanha/ }).first()).toBeVisible();
    await expect(page.getByRole("tab", { name: "Ativas (2)" })).toBeVisible();
    await expect(page.getByText("Rodando").first()).toBeVisible();
    await expect(page.getByText("Pausada").first()).toBeVisible();
    await expect(page.getByText("PAUSED")).toHaveCount(0);
    await expect(page.getByText(/provider|público congelado|efeito externo/i)).toHaveCount(0);
    await noSideScroll(page, "lista");

    await page.getByRole("button", { name: "Arquivar Teste controlado de vendas v3" }).click();
    await expect(page.getByText(/Nada é apagado/)).toBeVisible();
    expect(calls).not.toContain("eva_campaign_archive");
    await page.getByRole("button", { name: "Arquivar campanha" }).click();
    await expect.poll(() => calls.includes("eva_campaign_archive")).toBe(true);

    await page.getByRole("tab", { name: "Concluídas (1)" }).click();
    await expect(page.getByText("Piloto de julho")).toBeVisible();
    await expect(page.getByText("Concluída").first()).toBeVisible();
  });

  test(`Campanhas: assistente de 5 passos em ${viewport.width}px (${viewport.name})`, async ({
    page,
  }, testInfo) => {
    test.skip(testInfo.project.name !== "desktop-chromium", "O tamanho é definido aqui.");
    await page.setViewportSize({ width: viewport.width, height: viewport.height });
    const calls: string[] = [];
    await withCampaigns(page, calls);
    await page.goto("/campaigns?nova=1");

    await expect(page.getByRole("heading", { name: "Produto" })).toBeVisible({ timeout: 30_000 });
    await expect(page.getByText("MobiMedical").first()).toBeVisible();
    await noSideScroll(page, "produto");
    await page.getByRole("button", { name: /Continuar/ }).click();

    await expect(page.getByRole("heading", { name: "Público" })).toBeVisible();
    await page.getByTestId("audience-file").setInputFiles({
      name: "contatos.csv",
      mimeType: "text/csv",
      buffer: Buffer.from(
        "nome,telefone\nAna,41988760001\nBia,41988760002\nAna,41988760001\nX,123\n",
      ),
    });
    await expect(page.getByTestId("audience-counts")).toContainText("2");
    await noSideScroll(page, "público");
    await page.getByRole("button", { name: /Continuar/ }).click();

    await expect(page.getByRole("heading", { name: "Mensagem" })).toBeVisible();
    await expect(page.getByTestId("whatsapp-preview").first()).toContainText("Oi Maria, tudo bem?");
    await expect(page.getByText("Versão B")).toBeVisible();
    await noSideScroll(page, "mensagem");
    await page.getByRole("button", { name: /Continuar/ }).click();

    await expect(page.getByRole("heading", { name: "Envio" })).toBeVisible();
    await expect(page.getByTestId("sending-estimate")).toContainText("mensagens por dia");
    await noSideScroll(page, "envio");
    await page.getByRole("button", { name: /Revisar/ }).click();

    await expect(page.getByRole("heading", { name: "Revisar e iniciar" })).toBeVisible();
    await expect(page.getByTestId("review-ready")).toHaveText("2");
    await expect(page.getByRole("button", { name: /Iniciar campanha/ })).toBeEnabled();
    await noSideScroll(page, "revisão");
    expect(calls).toContain("insert:blast_campaigns");
    expect(calls).toContain("insert:blast_contacts");
    expect(calls).not.toContain("eva_campaign_launch");
  });
}
