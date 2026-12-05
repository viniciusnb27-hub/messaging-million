import { expect, test } from "./network-guard";
import { asDiretoria, RPC_FIXTURES } from "./diretoria-fixture";

// Integrações → MobiMedical / LSX (fornecedor) em 375px e 1440px, com dados sintéticos:
// conexão, custo por vida e custo mensal estimado, vidas Eva x LSX, rotinas com chave e as
// últimas falhas. Nada é ligado sozinho; a chave só grava depois do motivo. Não certifica dado real.
test.use({ bypassCSP: true });

const now = Date.now();
const iso = (offsetMs = 0) => new Date(now + offsetMs).toISOString();

const routine = (key: string, flagKey: string, patch: Record<string, unknown> = {}) => ({
  key,
  flagKey,
  enabled: false,
  flagUpdatedAt: null,
  lastRunAt: null,
  openFailures: 0,
  pending: 0,
  ...patch,
});

const STATUS = {
  empresaId: "empresa-layout-e2e",
  diretoria: true,
  generatedAt: iso(),
  lastSyncAt: iso(-3_600_000),
  routines: [
    routine("status_autoapply", "eva.lsx_status_autoapply", { lastRunAt: iso(-3_600_000) }),
    routine("profile_mirror", "eva.clinic_lsx_phone_mirror", { enabled: true, pending: 2 }),
    routine("patient_import", "eva.clinic_lsx_import", { openFailures: 1 }),
    routine("profile_import", "eva.clinic_lsx_profile_import"),
    routine("courtesy_sync", "eva.clinic_courtesy"),
    routine("trial_sync", "eva.clinic_trial"),
    routine("daily_reconciliation", "eva.finance_daily_reconciliation"),
  ],
  lastImport: {
    mode: "DRY_RUN",
    status: "COMPLETED",
    finishedAt: iso(-86_400_000),
    providerCount: 33,
    missingCount: 0,
    pagesRead: 1,
  },
  lives: {
    byStatus: {
      PAGANTE: { eva: 5, lsxActive: 4, lsxInactive: 1, lsxUnknown: 0 },
      CORTESIA: { eva: 32, lsxActive: 32, lsxInactive: 0, lsxUnknown: 0 },
      DEGUSTACAO: { eva: 2, lsxActive: 0, lsxInactive: 0, lsxUnknown: 2 },
    },
    bound: 39,
    evaActive: 39,
    lsxActive: 36,
    lsxInactive: 1,
    lsxUnknown: 2,
    divergent: 1,
    truncated: false,
  },
  cost: {
    coveredLives: 13,
    tier: {
      tierCode: "UNDER_500",
      minLives: 0,
      maxLives: 499,
      costPerLifeCents: 690,
      effectiveFrom: "2026-10-16",
    },
    estimatedMonthlyCents: 8970,
  },
  reconciliation: { reportDate: "2026-10-27", generatedAt: iso(-7_200_000), lsxDivergences: 2 },
  failures: [
    { source: "import", code: "lsx_unavailable", at: iso(-86_400_000) },
    { source: "sync", code: "sync_unknown", at: iso(-90_000_000) },
  ],
};

const LSX_REFERENCES = [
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
  test(`Integrações → LSX cabe e funciona em ${width}px`, async ({ page }, testInfo) => {
    test.skip(testInfo.project.name !== "desktop-chromium", "O tamanho é definido aqui.");
    await page.setViewportSize({ width, height: 900 });
    const errors: string[] = [];
    page.on("pageerror", (error) => errors.push(`${error.name}: ${error.message}`));
    RPC_FIXTURES.eva_lsx_supplier_status = STATUS;
    RPC_FIXTURES.eva_franchise_lsx_references = { references: LSX_REFERENCES };
    await asDiretoria(page);
    const flagCalls: Array<Record<string, unknown>> = [];
    await page.route("**/rest/v1/rpc/eva_lsx_supplier_set_flag", async (route) => {
      flagCalls.push(route.request().postDataJSON() as Record<string, unknown>);
      await route.fulfill({
        status: 200,
        contentType: "application/json",
        body: JSON.stringify({ key: "eva.clinic_lsx_import", enabled: true, updatedAt: iso() }),
      });
    });

    await page.goto("/integracoes?i=lsx");
    await expect(page.getByRole("heading", { name: /^MobiMedical \/ LSX$/ })).toBeVisible({
      timeout: 30_000,
    });
    for (const block of [
      "Conexão",
      "Limites e custos",
      "Uso",
      "Vidas na LSX e na Eva",
      "Rotinas",
      "Últimas falhas",
    ]) {
      await expect(page.getByRole("heading", { name: block, exact: true }), block).toBeVisible({
        timeout: 15_000,
      });
    }

    // Custo: referência por vida e custo mensal estimado.
    const cost = page.getByTestId("lsx-cost");
    await expect(cost).toContainText("R$ 89,70", { timeout: 15_000 });
    await expect(cost).toContainText("Vidas cobertas pelos planos ativos");
    await expect(cost.getByText("R$ 6,90").first()).toBeVisible();

    // Vidas: Eva x LSX com atalhos para a conciliação.
    const lives = page.getByTestId("lsx-lives");
    await expect(lives).toContainText("32 na Eva · 32 ativas na LSX");
    await expect(lives).toContainText("2 diferenças com a LSX");
    await expect(lives.getByRole("link", { name: /conciliação no Financeiro/ })).toHaveAttribute(
      "href",
      "/financeiro",
    );

    // Rotinas: estado e última execução; especialidades sem chave.
    for (const key of [
      "status_autoapply",
      "profile_mirror",
      "patient_import",
      "profile_import",
      "courtesy_sync",
      "trial_sync",
      "daily_reconciliation",
      "specialties",
    ]) {
      await expect(page.getByTestId(`lsx-routine-${key}`), key).toBeVisible();
    }
    await expect(page.getByTestId("lsx-routine-specialties")).toContainText("Sempre ligada");
    await expect(page.getByTestId("lsx-routine-patient_import")).toContainText("Só simulação");

    // Últimas falhas: frases, sem código técnico.
    await expect(page.getByTestId("lsx-failures")).toContainText(
      "A LSX está fora do ar ou instável",
    );

    // Nada liga sozinho; a chave pede motivo e só depois grava.
    expect(flagCalls).toHaveLength(0);
    await page.getByRole("switch", { name: "Importar pacientes da LSX: desligada" }).click();
    await page.getByRole("button", { name: "Ligar", exact: true }).click();
    await expect(page.getByRole("alert")).toContainText("Escreva o motivo");
    expect(flagCalls).toHaveLength(0);
    await page.getByLabel("Motivo (fica registrado)").fill("Aplicar a importação dos 33 pacientes");
    await page.getByRole("button", { name: "Ligar", exact: true }).click();
    await expect.poll(() => flagCalls.length).toBe(1);
    expect(flagCalls[0]).toMatchObject({
      p_flag_key: "eva.clinic_lsx_import",
      p_enabled: true,
      p_reason: "Aplicar a importação dos 33 pacientes",
    });

    // Sem jargão técnico e sem dado pessoal.
    const body = await page.locator("main").first().innerText();
    expect(body).not.toMatch(
      /eva\.clinic|eva\.lsx|_ENABLED|feature flag|worker|lsx_unavailable|sync_unknown/i,
    );
    expect(body).not.toMatch(/\d{3}\.\d{3}\.\d{3}-\d{2}/);

    const overflow = await page.evaluate(
      () => document.documentElement.scrollWidth - document.documentElement.clientWidth,
    );
    expect(overflow, "rolagem lateral da página").toBeLessThanOrEqual(0);
    expect(errors).toEqual([]);
  });
}
