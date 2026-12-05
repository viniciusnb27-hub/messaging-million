import AxeBuilder from "@axe-core/playwright";
import { expect, test, type Page } from "./network-guard";
import { PATIENT_PRIVACY_POLICY } from "../../src/lib/patient-privacy-policy";
import { PATIENT_TERMS_OF_USE } from "../../src/lib/patient-terms-of-use";

// Production CSP deliberately forbids loopback APIs. Only this synthetic
// browser context bypasses CSP; all outbound requests are intercepted below.
// This spec certifies UI behavior, not deployment CSP or real authentication.
test.use({ bypassCSP: true });

const SUPABASE = "http://127.0.0.1:54331";
const APP_ORIGIN = `http://127.0.0.1:${process.env.EVA_E2E_PORT ?? "3101"}`;
const empresa = { id: "empresa-e2e", name: "Empresa Sintética", slug: "empresa-e2e", active: true };
const academySnapshot = {
  courses: [{ id: "course-e2e", title: "Curso E2E", pass_score_bps: 7000 }],
  modules: [],
  lessons: [],
  enrollments: [
    {
      id: "enrollment-a",
      course_id: "course-e2e",
      user_id: "student-a",
      status: "PASSED",
      progress_bps: 10000,
    },
    {
      id: "enrollment-b",
      course_id: "course-e2e",
      user_id: "student-b",
      status: "ENROLLED",
      progress_bps: 2500,
    },
  ],
  progress: [],
  certifications: [],
  externalEffects: false,
};

function jwt(role: string, userId: string) {
  const enc = (value: unknown) => Buffer.from(JSON.stringify(value)).toString("base64url");
  return `${enc({ alg: "none", typ: "JWT" })}.${enc({ sub: userId, role, exp: Math.floor(Date.now() / 1000) + 3600 })}.synthetic-signature`;
}

async function authenticated(
  page: Page,
  role: string,
  userId = `${role}-e2e`,
  options: {
    clientSelfContext?: unknown;
    patientBffEnabled?: boolean;
    /** Several companies, each with its own runtime capabilities and flags. */
    empresas?: Array<{
      empresa: typeof empresa;
      capabilities: string[];
      featureFlags: Record<string, boolean>;
    }>;
  } = {},
) {
  page.on("pageerror", (error) => console.error("synthetic-page-error", error.message));
  const accessToken = jwt(role, userId);
  let emergencyCalls = 0;
  const session = {
    access_token: accessToken,
    refresh_token: `synthetic-refresh`,
    token_type: "bearer",
    expires_in: 3600,
    expires_at: Math.floor(Date.now() / 1000) + 3600,
    user: {
      id: userId,
      aud: "authenticated",
      role: "authenticated",
      email: `${userId}@example.test`,
    },
  };
  await page.addInitScript(({ key, value }) => localStorage.setItem(key, JSON.stringify(value)), {
    key: "sb-127-auth-token",
    value: session,
  });
  await page.route("**/*", async (route) => {
    const url = route.request().url();
    if (
      options.patientBffEnabled === false &&
      url.startsWith(APP_ORIGIN) &&
      new URL(url).pathname === "/api/patient-auth/session"
    )
      // The account is authenticated through the legacy path, so trial
      // eligibility remains unknown and must not enable the emergency CTA.
      return route.fulfill({
        status: 200,
        contentType: "application/json",
        body: JSON.stringify({ enabled: false, state: "anonymous" }),
      });
    if (!url.startsWith(SUPABASE)) {
      if (new URL(url).origin === APP_ORIGIN) return route.continue();
      return route.abort();
    }
    if (url.includes("/auth/v1/user"))
      return route.fulfill({
        status: 200,
        contentType: "application/json",
        body: JSON.stringify(session.user),
      });
    if (url.includes("/rest/v1/user_roles"))
      return route.fulfill({
        status: 200,
        contentType: "application/json",
        body: JSON.stringify([{ role }]),
      });
    if (url.includes("/rest/v1/profiles"))
      return route.fulfill({
        status: 200,
        contentType: "application/json",
        body: JSON.stringify({ active: true }),
      });
    if (url.includes("/rest/v1/crm_empresa_members"))
      return route.fulfill({
        status: 200,
        contentType: "application/json",
        body: JSON.stringify(role === "client" ? [] : [{ role, crm_empresas: empresa }]),
      });
    if (url.includes("/rest/v1/rpc/eva_list_available_empresas"))
      return route.fulfill({
        status: 200,
        contentType: "application/json",
        body: JSON.stringify(
          role === "client"
            ? []
            : (options.empresas?.map((item) => ({ ...item.empresa, role })) ?? [
                { ...empresa, role },
              ]),
        ),
      });
    if (url.includes("/rest/v1/rpc/eva_my_runtime_context") && options.empresas) {
      const requested = (route.request().postDataJSON() as { p_empresa_id?: string } | null)
        ?.p_empresa_id;
      const item = options.empresas.find((candidate) => candidate.empresa.id === requested);
      if (!item) return route.fulfill({ status: 403, body: "{}" });
      return route.fulfill({
        status: 200,
        contentType: "application/json",
        body: JSON.stringify({
          userId,
          empresaId: item.empresa.id,
          roles: [role],
          positionKeys: [],
          capabilities: item.capabilities,
          businessUnitIds: [],
          primaryBusinessUnitId: null,
          featureFlags: item.featureFlags,
          ownerCLevel: false,
          degraded: false,
        }),
      });
    }
    if (url.includes("/rest/v1/rpc/eva_academy_snapshot"))
      return route.fulfill({
        status: 200,
        contentType: "application/json",
        body: JSON.stringify(academySnapshot),
      });
    if (url.includes("/rest/v1/rpc/eva_my_runtime_context"))
      return route.fulfill({
        status: 200,
        contentType: "application/json",
        body: JSON.stringify({
          userId,
          empresaId: role === "client" ? null : empresa.id,
          roles: [role],
          positionKeys: [],
          capabilities:
            role === "franchise_manager" ? ["franchise.own.read"] : role === "client" ? [] : ["*"],
          businessUnitIds: [],
          primaryBusinessUnitId: null,
          featureFlags: {},
          ownerCLevel: role === "c_level",
          degraded: false,
        }),
      });
    if (url.includes("/rest/v1/rpc/eva_my_operations"))
      return route.fulfill({
        status: 200,
        contentType: "application/json",
        body: JSON.stringify(role === "client" ? [] : [{ empresa_id: empresa.id, role }]),
      });
    if (url.includes("/rest/v1/rpc/eva_patient_portal_self_registration_status"))
      return route.fulfill({
        status: 200,
        contentType: "application/json",
        body: JSON.stringify({
          accountOnly: true,
          clinicLinkPending: true,
          externalEffects: false,
        }),
      });
    if (url.includes("/rest/v1/rpc/eva_product_by_code"))
      return route.fulfill({
        status: 200,
        contentType: "application/json",
        body: JSON.stringify({ id: "product-mobimedical", code: "MOBIMEDICAL" }),
      });
    if (url.includes("/rest/v1/rpc/eva_clinic_patient_self_context"))
      return route.fulfill({
        status: 200,
        contentType: "application/json",
        body: JSON.stringify(
          options.clientSelfContext ?? {
            externalEffects: false,
            contexts: [
              {
                empresaId: empresa.id,
                productId: "product-mobimedical",
                beneficiaryClientId: "client-e2e",
              },
            ],
          },
        ),
      });
    if (url.includes("/rest/v1/rpc/eva_client_health_snapshot"))
      return route.fulfill({
        status: 200,
        contentType: "application/json",
        body: JSON.stringify({
          empresaId: empresa.id,
          productId: "product-mobimedical",
          entitlements: [],
          appointmentRequests: [],
          appointments: [],
          beneficiaries: [],
          beneficiaryClientId: "client-e2e",
          clinicalDataBoundary: "MINIMUM_OPERATIONAL_ONLY",
          externalEffects: false,
          generatedAt: new Date().toISOString(),
        }),
      });
    if (url.includes("/rest/v1/rpc/eva_clinic_patient_readiness"))
      return route.fulfill({
        status: 200,
        contentType: "application/json",
        body: JSON.stringify({
          status: "READY_TO_REQUEST",
          beneficiaryClientId: "client-e2e",
          authLinked: true,
          identityPresent: true,
          providerVerified: true,
          providerConfigured: true,
          trialAvailable: true,
          paidBenefitRecorded: false,
          canRequest: true,
          eligibilityConfirmed: false,
          externalEffects: false,
        }),
      });
    if (url.includes("/functions/v1/eva-clinic-emergency-session")) {
      emergencyCalls += 1;
      return route.fulfill({
        status: 200,
        contentType: "application/json",
        body: JSON.stringify({ ok: false, status: "UNKNOWN", externalEffects: false }),
      });
    }
    if (url.includes("/rest/v1/"))
      return route.fulfill({ status: 200, contentType: "application/json", body: "[]" });
    return route.abort();
  });
  await page.addInitScript(
    ({ id, userId }) => localStorage.setItem(`eva:selected-empresa:${userId}`, id),
    { id: empresa.id, userId },
  );
  await page.exposeFunction("__syntheticEmergencyCalls", () => emergencyCalls);
}

async function nativePatient(
  page: Page,
  baseURL: string | undefined,
  options: { catalog?: (args: Record<string, unknown>) => unknown } = {},
) {
  const loopback = new URL(baseURL ?? "");
  if (loopback.protocol !== "http:" || loopback.hostname !== "127.0.0.1")
    throw new Error("Native patient fixture requires the loopback test server.");
  const patientOrigin = "https://app.mobimedical.com.br";
  const scope = {
    empresaId: "11111111-1111-4111-8111-111111111111",
    productId: "22222222-2222-4222-8222-222222222222",
    beneficiaryClientId: "33333333-3333-4333-8333-333333333333",
  };
  const trialId = "55555555-5555-4555-8555-555555555555";
  const calls = { session: 0, preparation: 0, emergency: 0, unexpected: [] as string[] };
  // The real hostname selects PatientAuthProvider. Intercept before navigation:
  // no request is continued to that host, Supabase, LSX or another provider.
  // Only this server's document/static files are fetched, without redirects.
  await page.route("**/*", async (route) => {
    const request = route.request();
    const url = new URL(request.url());
    const json = (data: unknown) =>
      route.fulfill({ status: 200, contentType: "application/json", body: JSON.stringify(data) });
    if (url.origin !== patientOrigin) {
      calls.unexpected.push(`${request.method()} ${url.origin}${url.pathname}`);
      return route.abort();
    }
    if (url.pathname === "/api/patient-auth/session" && request.method() === "GET") {
      calls.session += 1;
      return json({
        enabled: true,
        state: "authenticated",
        pinConfigured: true,
        unlockedUntil: new Date(Date.now() + 15 * 60_000).toISOString(),
        user: {
          id: "44444444-4444-4444-8444-444444444444",
          fullName: "Paciente sintético",
          user_metadata: { full_name: "Paciente sintético" },
        },
      });
    }
    if (url.pathname === "/api/patient-auth/proxy" && request.method() === "POST") {
      const body = request.postDataJSON() as {
        kind: string;
        name: string;
        args: Record<string, unknown>;
      };
      if (body.kind === "rpc") {
        const data: Record<string, unknown> = {
          eva_clinic_patient_self_context: { externalEffects: false, contexts: [scope] },
          // Histórico de consultas do portal (F11): com a flag desligada responde enabled=false.
          eva_patient_consultation_history: { enabled: false, items: [], externalEffects: false },
          eva_clinic_patient_readiness: {
            status: "READY_TO_REQUEST",
            beneficiaryClientId: scope.beneficiaryClientId,
            authLinked: true,
            identityPresent: true,
            providerVerified: true,
            providerConfigured: true,
            trialAvailable: true,
            paidBenefitRecorded: false,
            canRequest: true,
            eligibilityConfirmed: false,
            externalEffects: false,
          },
          eva_client_health_snapshot: {
            ...scope,
            snapshotClass: "EVA_CLIENT_HEALTH",
            accessRole: "HOLDER",
            canViewPayments: false,
            relationships: [],
            entitlements: [],
            appointmentRequests: [],
            appointments: [],
            clinicalDataBoundary: "MINIMUM_OPERATIONAL_ONLY",
            externalEffects: false,
            generatedAt: new Date().toISOString(),
          },
          eva_patient_privacy_policy_status: {
            accepted: true,
            versionId: PATIENT_PRIVACY_POLICY.versionId,
            contentSha256: PATIENT_PRIVACY_POLICY.contentSha256,
          },
          eva_patient_terms_status: {
            accepted: true,
            versionId: PATIENT_TERMS_OF_USE.versionId,
            contentSha256: PATIENT_TERMS_OF_USE.contentSha256,
          },
          eva_patient_plan_self_context: { plans: [], contracts: [], externalEffects: false },
          // The start page checks for a seller proposal; this patient has none.
          eva_patient_sales_proposals: { proposals: [] },
          eva_patient_plan_claim_dependent: { claimed: false, externalEffects: false },
          eva_patient_plan_financial_context: {
            role: "holder",
            contractId: null,
            financialStatus: "PENDENTE",
            coverageUntil: null,
            canConsultPaid: false,
            contracts: [],
          },
          // Pacote de sessões: flag eva.clinic_session_package desligada.
          eva_clinic_session_package_context: { enabled: false, externalEffects: false },
          eva_patient_clinic_trial_eligibility: {
            eligible: true,
            trialAvailable: true,
            providerPlanId: 207,
            externalEffects: false,
          },
        };
        if (body.name === "eva_patient_clinic_trial_prepare") {
          expect(body.args).toEqual({ p_consent_accepted: true });
          calls.preparation += 1;
          return json({
            data: {
              ...scope,
              clientId: scope.beneficiaryClientId,
              trialId,
              status: "READY",
              providerPlanId: 207,
              externalEffects: false,
            },
          });
        }
        if (Object.hasOwn(data, body.name)) return json({ data: data[body.name] });
      }
      if (body.kind === "function" && body.name === "eva-clinic-catalog")
        return json({ data: { ok: true, result: options.catalog?.(body.args) ?? [] } });
      if (body.kind === "function" && body.name === "eva-clinic-emergency-session") {
        expect(body.args).toMatchObject({
          empresa_id: scope.empresaId,
          product_id: scope.productId,
          beneficiary_client_id: scope.beneficiaryClientId,
          trial_provisioning_id: trialId,
        });
        calls.emergency += 1;
        return json({ data: { ok: false, status: "UNKNOWN", externalEffects: false } });
      }
      calls.unexpected.push(`${body.kind} ${body.name}`);
      return route.abort();
    }
    if (
      request.method() === "GET" &&
      (url.pathname === "/cliente/saude" ||
        url.pathname === "/favicon.ico" ||
        url.pathname.startsWith("/assets/") ||
        url.pathname.startsWith("/brand/") ||
        url.pathname.startsWith("/fonts/"))
    ) {
      const response = await route.fetch({
        url: new URL(url.pathname + url.search, loopback).href,
        maxRedirects: 0,
      });
      return route.fulfill({ response });
    }
    calls.unexpected.push(`${request.method()} ${url.pathname}`);
    return route.abort();
  });
  await page.exposeFunction("__syntheticEmergencyCalls", () => calls.emergency);
  return { calls, url: `${patientOrigin}/cliente/saude` };
}

test("synthetic authenticated closure journeys stay inside loopback Supabase", async ({ page }) => {
  await authenticated(page, "c_level", "admin-e2e");
  await page.goto("/gestao/academy");
  await expect(page.getByText("enrollment-a")).toBeVisible();
  await expect(page.getByText("enrollment-b")).toBeVisible();
  await expect(page.getByText("student-a")).toBeVisible();
  await expect(page.getByText("student-b")).toBeVisible();
  await expect(page.getByRole("button", { name: /emitir certificação/i })).toHaveCount(0);
});

const alfa = { id: "empresa-alfa", name: "Alfa Sintética", slug: "alfa", active: true };
const mobi = { id: "empresa-mobi", name: "MobiMedical Sintética", slug: "mobi", active: true };
const twoEmpresas = [
  { empresa: alfa, capabilities: [], featureFlags: {} },
  {
    empresa: mobi,
    capabilities: ["*"],
    featureFlags: { "eva.executive_bi": true, "eva.executive_management": true },
  },
];

test("a user with two companies lands on the one with executive access", async ({ page }) => {
  await authenticated(page, "c_level", "owner-e2e", { empresas: twoEmpresas });
  await page.goto("/");
  await expect
    .poll(() => page.evaluate(() => localStorage.getItem("eva:selected-empresa:owner-e2e")))
    .toBe(mobi.id);
  // Single view: there is no company switcher to pick another one.
  await expect(page.getByRole("button", { name: /Empresa ativa:/ })).toHaveCount(0);
});

for (const role of ["seller", "supervisor"] as const) {
  test(`synthetic ${role} sees learner Academy`, async ({ page }) => {
    await authenticated(page, role, `${role}-e2e`);
    await page.goto("/academy");
    await expect(page.getByRole("heading", { name: "Academy EVA", exact: true })).toBeVisible();
  });
}

test("synthetic franchise cannot see administrative Academy", async ({ page }) => {
  await authenticated(page, "franchise_manager", "franchise-e2e");
  await page.goto("/gestao/academy");
  await expect(page).not.toHaveURL(/\/gestao\/academy$/);
  await expect(page.getByText("enrollment-a")).toHaveCount(0);
});

test("synthetic client trial CTA blocks UNKNOWN retry", async ({ page, baseURL }) => {
  const patient = await nativePatient(page, baseURL);
  await page.goto(patient.url);
  await expect(page.getByRole("button", { name: "Bloquear acesso", exact: true })).toBeVisible();
  const cta = page.getByTestId("patient-emergency-start");
  await expect(cta).toBeVisible();
  await expect(cta).toHaveText(/fazer primeira consulta gratuita/i);
  // Consent by action: no checkbox; the line under the button quotes it.
  await expect(page.getByRole("checkbox")).toHaveCount(0);
  await expect(cta).toHaveAccessibleDescription(
    /Ao iniciar, você autoriza: “Autorizo compartilhar minha identidade clínica para preparar esta consulta gratuita.”/i,
  );
  await expect(cta).toBeEnabled();
  await cta.click();
  await expect(
    page.getByText(/não conseguimos confirmar se o seu atendimento foi aberto/i),
  ).toBeVisible();
  await expect(cta).toBeDisabled();
  await expect.poll(() => page.evaluate(() => (window as any).__syntheticEmergencyCalls())).toBe(1);
  expect(patient.calls.session).toBeGreaterThan(0);
  expect(patient.calls.preparation).toBe(1);
  expect(patient.calls.unexpected).toEqual([]);
});

test("synthetic client denies malformed self context without emergency call", async ({ page }) => {
  await authenticated(page, "client", "client-malformed-self-e2e", { clientSelfContext: [] });
  await page.goto("/cliente/saude");
  await page
    .getByRole("button", { name: "Atualizar", exact: true, disabled: false })
    .waitFor({ state: "visible" });
  await expect(
    page.getByRole("alert").getByText("Não foi possível conferir seu acesso clínico.", {
      exact: true,
    }),
  ).toBeVisible();
  await expect(page.getByRole("alert")).toContainText("Nenhum benefício será presumido.");
  await expect(page.getByTestId("patient-emergency-start")).toHaveCount(0);
  await expect.poll(() => page.evaluate(() => (window as any).__syntheticEmergencyCalls())).toBe(0);
});

test("synthetic self-registered client remains account-only without emergency call", async ({
  page,
}) => {
  await authenticated(page, "client", "client-empty-self-e2e", {
    clientSelfContext: { externalEffects: false, contexts: [] },
    patientBffEnabled: false,
  });
  await page.goto("/cliente/saude");
  await page
    .getByRole("button", { name: "Atualizar", exact: true, disabled: false })
    .waitFor({ state: "visible" });
  await expect(
    page.getByRole("heading", { name: "Seu acesso está pronto", exact: true }),
  ).toBeVisible();
  await expect(
    page.getByText(
      "Estamos conferindo qual opção está disponível para você. Tente atualizar esta tela em instantes.",
    ),
  ).toBeVisible();
  await expect(page.getByTestId("patient-emergency-start")).toHaveCount(0);
  await expect(page.getByRole("button", { name: /iniciar pronto atendimento/i })).toHaveCount(0);
  await expect.poll(() => page.evaluate(() => (window as any).__syntheticEmergencyCalls())).toBe(0);
});

// WCAG 2.1 A/AA (axe) and a clean console on the main authenticated screens,
// rendered over the synthetic loopback Supabase (empty lists by default).
const mainScreens = ["/dashboard", "/crm", "/inbox", "/financeiro", "/gestao/academy", "/academy"];
for (const screen of mainScreens) {
  test(`main screen meets WCAG 2.1 AA without console errors: ${screen}`, async ({ page }) => {
    const consoleErrors: string[] = [];
    page.on("console", (message) => {
      if (message.type() === "error") consoleErrors.push(message.text());
    });
    page.on("pageerror", (error) => consoleErrors.push(`pageerror: ${error.message}`));
    await authenticated(page, "c_level", "admin-e2e");
    await page.goto(screen);
    await expect(page.locator("main").first()).toBeVisible();
    await page.waitForLoadState("networkidle");

    const { violations } = await new AxeBuilder({ page })
      .withTags(["wcag2a", "wcag2aa", "wcag21a", "wcag21aa"])
      .analyze();
    expect(
      violations.map((violation) => ({
        id: violation.id,
        nodes: violation.nodes.map((node) => ({
          target: node.target.join(" "),
          detail: node.any[0]?.message ?? node.failureSummary,
        })),
      })),
    ).toEqual([]);
    expect(consoleErrors).toEqual([]);
  });
}

const executiveEmpresa = [
  {
    empresa,
    capabilities: ["*"],
    featureFlags: { "eva.executive_management": true },
  },
];

test("the executive board reads the EVA manual: chapters, diagrams and search", async ({
  page,
}) => {
  await authenticated(page, "c_level", "manual-e2e", { empresas: executiveEmpresa });
  await page.goto("/sistema/manual");
  await expect(
    page.getByRole("heading", { level: 1, name: "Manual e documentação" }),
  ).toBeVisible();
  const chapters = page.getByRole("navigation", { name: "Capítulos do manual" });
  // On phones the chapter list is folded into a <details>.
  const fold = chapters.locator("summary");
  if (await fold.isVisible()) await fold.click();
  await chapters
    .getByRole("link", { name: /Jornada do cliente/ })
    .filter({ visible: true })
    .first()
    .click();
  await expect(page).toHaveURL(/\/sistema\/manual\/jornada-do-cliente$/);
  await expect(page.getByTestId("manual-diagram").first().locator("svg")).toBeVisible();
  await page.getByRole("searchbox", { name: "Buscar no manual" }).fill("multa");
  await expect(page.getByRole("heading", { name: /resultados? para “multa”/ })).toBeVisible();
});

test("the executive board opens the operating documentation tab on a 375px phone", async ({
  page,
}) => {
  await page.setViewportSize({ width: 375, height: 812 });
  await authenticated(page, "c_level", "manual-docs-e2e", { empresas: executiveEmpresa });
  await page.goto("/sistema/manual");
  await page.getByRole("tab", { name: "Documentação de operação" }).click();
  await expect(page).toHaveURL(/\/sistema\/manual\?aba=documentacao$/);
  await expect(page.getByRole("navigation", { name: "Documentos" })).toBeVisible();
  const overflow = await page.evaluate(
    () => document.documentElement.scrollWidth - window.innerWidth,
  );
  expect(overflow).toBeLessThanOrEqual(0);
});

test("a seller cannot open the EVA manual", async ({ page }) => {
  await authenticated(page, "seller", "manual-seller-e2e");
  await page.goto("/sistema/manual");
  await expect(page).not.toHaveURL(/\/sistema\/manual/);
  await expect(page.getByRole("heading", { name: "Manual e documentação" })).toHaveCount(0);
});

// Fonte única: as abas Consultas e Saúde mental mostram, juntas, TODAS as especialidades
// que a LSX devolve (não só 4), com o preço da regra única, em 375px e 1440px.
for (const viewport of [
  { width: 375, height: 812 },
  { width: 1440, height: 900 },
]) {
  test(`portal lista todas as especialidades da LSX com preço (${viewport.width}px)`, async ({
    page,
    baseURL,
  }) => {
    await page.setViewportSize(viewport);
    const live = Array.from({ length: 18 }, (_, index) => ({
      id: index + 1,
      name: `Especialidade sintética ${String(index + 1).padStart(2, "0")}`,
    }));
    live.push({ id: 99, name: "Psicologia sintética" });
    const catalogActions: string[] = [];
    const patient = await nativePatient(page, baseURL, {
      catalog: (args) => {
        catalogActions.push(String(args.action));
        if (args.action === "specialties") return live;
        if (args.action === "business_days") return ["2026-11-03"];
        if (args.action === "available_times") return ["10:00"];
        return [];
      },
    });
    await page.goto(patient.url);
    await page.getByRole("button", { name: "Consultas", exact: true }).first().click();
    const select = page.getByRole("combobox", { name: "Especialidade" });
    await expect(select).toBeEnabled();
    // 18 especialidades + a opção "Selecione"; Psicologia fica em Saúde mental.
    await expect(select.locator("option")).toHaveCount(live.length);
    await select.selectOption("1");
    await expect(page.getByTestId("patient-specialty-price")).toHaveText(
      "Valor da consulta: R$149,90; assinante: R$99,90.",
    );
    await page.getByRole("button", { name: "Saúde mental", exact: true }).first().click();
    await expect(select.locator("option")).toHaveCount(2);
    await select.selectOption("99");
    await expect(page.getByTestId("patient-specialty-price")).toHaveText(
      "Valor da consulta: R$75,00; assinante: R$49,90.",
    );
    const overflow = await page.evaluate(
      () => document.documentElement.scrollWidth - document.documentElement.clientWidth,
    );
    expect(overflow).toBeLessThanOrEqual(0);
    expect(catalogActions).toContain("specialties");
    expect(patient.calls.unexpected).toEqual([]);
  });
}
