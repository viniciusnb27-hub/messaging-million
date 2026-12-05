import { expect as expectBase, test, type Page } from "./network-guard";
import { resolvePatientOrigin } from "../../supabase/functions/_shared/patient-origin";
import { PATIENT_PRIVACY_POLICY } from "../../src/lib/patient-privacy-policy";
import { PATIENT_TERMS_OF_USE } from "../../src/lib/patient-terms-of-use";
import { alvo } from "./matriz/alvo";

const expect = expectBase.configure({ timeout: 20_000 });
// Portal do paciente: o titular tem dois dependentes vinculados, mas o plano cobre só um.
// Ao tocar no que não tem cobertura o servidor recusa (403) e a tela explica, sem erro.
// O BFF e o /proxy são sintéticos; nada chega ao Supabase.
test.use({ bypassCSP: true });
test.skip(alvo.modo !== "ci", "Casos sintéticos: rodam no CI e na pilha descartável.");

const PATIENT_ORIGIN = resolvePatientOrigin(undefined);
const SCOPE = { empresaId: "empresa-e2e", productId: "produto-e2e" };
const TITULAR = "cliente-titular";
const COBERTO = "cliente-dep-coberto";
const SEM_COBERTURA = "cliente-dep-sem-cobertura";
const FUTURO = "2099-12-31T00:00:00.000Z";

type Resposta = { status?: number; body: unknown };

function rpc(nome: string, args: Record<string, unknown>): Resposta {
  const alvoId = (args.p_beneficiary_client_id as string | null) ?? TITULAR;
  switch (nome) {
    case "eva_patient_privacy_policy_status":
      return {
        body: {
          accepted: true,
          versionId: PATIENT_PRIVACY_POLICY.versionId,
          contentSha256: PATIENT_PRIVACY_POLICY.contentSha256,
        },
      };
    case "eva_patient_terms_status":
      return {
        body: {
          accepted: true,
          versionId: PATIENT_TERMS_OF_USE.versionId,
          contentSha256: PATIENT_TERMS_OF_USE.contentSha256,
        },
      };
    case "eva_clinic_patient_self_context":
      return {
        body: { externalEffects: false, contexts: [{ ...SCOPE, beneficiaryClientId: TITULAR }] },
      };
    case "eva_patient_portal_self_registration_status":
      return { body: { accountOnly: false, clinicLinkPending: false, externalEffects: false } };
    case "eva_clinic_patient_readiness":
      if (alvoId === SEM_COBERTURA) return { status: 403, body: { error: "operation_denied" } };
      return {
        body: {
          status: "READY_TO_REQUEST",
          beneficiaryClientId: alvoId,
          authLinked: true,
          identityPresent: true,
          providerVerified: true,
          providerConfigured: true,
          trialAvailable: false,
          paidBenefitRecorded: false,
          canRequest: true,
          eligibilityConfirmed: false,
          externalEffects: false,
        },
      };
    case "eva_client_health_snapshot":
      return {
        body: {
          ...SCOPE,
          beneficiaryClientId: alvoId,
          snapshotClass: "EVA_CLIENT_HEALTH",
          accessRole: "HOLDER",
          canViewPayments: true,
          responsibleClientId: TITULAR,
          relationships: [
            { beneficiary_client_id: COBERTO },
            { beneficiary_client_id: SEM_COBERTURA },
          ],
          entitlements: [],
          appointmentRequests: [],
          appointments: [],
          clinicalDataBoundary: "MINIMUM_OPERATIONAL_ONLY",
          externalEffects: false,
          generatedAt: new Date().toISOString(),
        },
      };
    case "eva_patient_plan_self_context":
      return {
        body: { plans: [], contracts: [], identityRequired: false, externalEffects: false },
      };
    case "eva_patient_plan_financial_context":
      return {
        body: {
          role: "holder",
          contractId: null,
          financialStatus: "PAGANTE",
          coverageUntil: FUTURO,
          canConsultPaid: true,
          contracts: [],
          externalEffects: false,
        },
      };
    case "eva_patient_clinic_trial_eligibility":
      return {
        body: {
          eligible: false,
          trialAvailable: false,
          providerPlanId: 207,
          externalEffects: false,
        },
      };
    case "eva_patient_sales_proposals":
      return { body: { proposals: [] } };
    case "eva_patient_plan_contract_terms":
      return { body: { contracts: [] } };
    case "eva_patient_plan_change_context":
    case "eva_patient_plan_dependent_remove_context":
      return { body: { enabled: false, externalEffects: false } };
    default:
      return { body: {} };
  }
}

async function abrir(page: Page, baseURL: string | undefined) {
  await page.setViewportSize({ width: 375, height: 812 });
  const loopback = new URL(baseURL ?? "");
  if (loopback.protocol !== "http:" || loopback.hostname !== "127.0.0.1")
    throw new Error("Este caso exige o servidor de teste em loopback.");
  const erros: string[] = [];
  page.on("pageerror", (e) => erros.push(`${e.name}: ${e.message}`));
  await page.route("**/*", async (route) => {
    const request = route.request();
    const url = new URL(request.url());
    const json = (data: unknown, status = 200) =>
      route.fulfill({
        status,
        contentType: "application/json",
        headers: { "cache-control": "no-store" },
        body: JSON.stringify(data),
      });
    if (url.origin !== PATIENT_ORIGIN) return route.abort();
    if (url.pathname === "/api/patient-auth/session" && request.method() === "GET")
      return json({
        enabled: true,
        state: "authenticated",
        pinConfigured: true,
        unlockedUntil: new Date(Date.now() + 15 * 60_000).toISOString(),
        user: { id: "sintetico", fullName: "Paciente", user_metadata: { full_name: "Paciente" } },
      });
    if (url.pathname === "/api/patient-auth/first-access/session")
      return json({ state: "unavailable", limited: true });
    if (url.pathname === "/api/patient-auth/proxy" && request.method() === "POST") {
      const corpo = (request.postDataJSON() ?? {}) as {
        kind?: string;
        name?: string;
        args?: Record<string, unknown>;
      };
      if (corpo.kind !== "rpc") return json({ data: {} });
      const r = rpc(String(corpo.name), corpo.args ?? {});
      return r.status ? json(r.body, r.status) : json({ data: r.body });
    }
    if (url.pathname.startsWith("/api/")) return json({ error: "not_found" }, 404);
    if (request.method() === "GET") {
      const response = await route.fetch({
        url: new URL(url.pathname + url.search, loopback).href,
        maxRedirects: 0,
      });
      return route.fulfill({ response });
    }
    return route.abort();
  });
  await page.goto(`${PATIENT_ORIGIN}/cliente/saude`);
  return { erros };
}

test("[PAC-40] dependente sem cobertura sai da escolha e a tela explica, sem erro, em 375px", async ({
  page,
  baseURL,
}) => {
  const { erros } = await abrir(page, baseURL);
  const quem = page.getByRole("group", { name: "Quem vai ser atendido?" });
  await expect(quem.getByRole("button", { name: "Dependente 2" })).toBeVisible();
  await quem.getByRole("button", { name: "Dependente 2" }).click();

  await expect(page.getByText("Esta pessoa não está coberta pelo seu plano atual.")).toBeVisible();
  await expect(quem.getByRole("button", { name: "Dependente 2" })).toHaveCount(0);
  await expect(quem.getByRole("button", { name: "Dependente 1" })).toBeVisible();
  await expect(page.getByText("Não foi possível conferir seu acesso clínico")).toHaveCount(0);
  expect(
    await page.evaluate(
      () => document.documentElement.scrollWidth - document.documentElement.clientWidth <= 0,
    ),
  ).toBe(true);
  expect(erros).toEqual([]);
});
