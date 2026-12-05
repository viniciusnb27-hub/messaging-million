import { expect as expectBase, test, type Page } from "./network-guard";
import { resolvePatientOrigin } from "../../supabase/functions/_shared/patient-origin";
import { PATIENT_PRIVACY_POLICY } from "../../src/lib/patient-privacy-policy";
import { PATIENT_TERMS_OF_USE } from "../../src/lib/patient-terms-of-use";
import { alvo } from "./matriz/alvo";

// Sob o limite de CPU da pilha descartável o portal e o app levam mais de 5 s para a primeira tela.
const expect = expectBase.configure({ timeout: 20_000 });
// Matriz de entrada, portal do paciente (tipos), no navegador: cada tipo de paciente abre o portal
// já logado e vê a tela certa (consulta disponível ou não, PIX, oferta de plano).
// IDs [PAC-3x] do relatório da frente 11. O BFF e o /proxy são sintéticos.
test.use({ bypassCSP: true });
test.skip(alvo.modo !== "ci", "Casos sintéticos: rodam no CI e na pilha descartável.");
test.beforeEach(() => {
  test.setTimeout(90_000);
});

const PATIENT_ORIGIN = resolvePatientOrigin(undefined);
const SCOPE = { empresaId: "empresa-e2e", productId: "produto-e2e" };
const CLIENT_ID = "cliente-e2e";
const FUTURO = "2099-12-31T00:00:00.000Z";

type Tipo = {
  financeiro: {
    status: string;
    canConsultPaid: boolean;
    coverageUntil?: string;
    role: "holder" | "dependent";
    billingMode?: string;
  } | null;
  dependente?: boolean;
  degustacao?: boolean;
  pix?: boolean;
};

const TIPOS: Record<string, Tipo> = {
  pagante: {
    financeiro: { status: "PAGANTE", canConsultPaid: true, coverageUntil: FUTURO, role: "holder" },
  },
  dependente: {
    financeiro: {
      status: "PAGANTE",
      canConsultPaid: true,
      coverageUntil: FUTURO,
      role: "dependent",
    },
    dependente: true,
  },
  dependenteSemCobertura: {
    financeiro: { status: "ATRASADO", canConsultPaid: false, role: "dependent" },
    dependente: true,
  },
  cortesia: {
    financeiro: {
      status: "PAGANTE",
      canConsultPaid: true,
      coverageUntil: FUTURO,
      role: "holder",
      billingMode: "COURTESY",
    },
  },
  degustacao: { financeiro: null, degustacao: true },
  inadimplente: {
    financeiro: { status: "ATRASADO", canConsultPaid: false, role: "holder" },
    pix: true,
  },
  suspenso: {
    financeiro: { status: "ATRASADO", canConsultPaid: false, role: "holder" },
    pix: true,
  },
  cancelado: { financeiro: { status: "CANCELADO", canConsultPaid: false, role: "holder" } },
  oportunidade: { financeiro: null },
};

async function abrirComo(page: Page, baseURL: string | undefined, nomeProjeto: string, tipo: Tipo) {
  await page.setViewportSize(
    nomeProjeto.startsWith("mobile") ? { width: 375, height: 812 } : { width: 1440, height: 900 },
  );
  const loopback = new URL(baseURL ?? "");
  if (loopback.protocol !== "http:" || loopback.hostname !== "127.0.0.1")
    throw new Error("Este caso exige o servidor de teste em loopback.");
  const erros: string[] = [];
  const inesperados: string[] = [];
  page.on("pageerror", (e) => erros.push(`${e.name}: ${e.message}`));
  const rpc = (nome: string): unknown => {
    switch (nome) {
      case "eva_patient_privacy_policy_status":
        return {
          accepted: true,
          versionId: PATIENT_PRIVACY_POLICY.versionId,
          contentSha256: PATIENT_PRIVACY_POLICY.contentSha256,
        };
      case "eva_patient_terms_status":
        return {
          accepted: true,
          versionId: PATIENT_TERMS_OF_USE.versionId,
          contentSha256: PATIENT_TERMS_OF_USE.contentSha256,
        };
      case "eva_clinic_patient_self_context":
        return { externalEffects: false, contexts: [{ ...SCOPE, beneficiaryClientId: CLIENT_ID }] };
      case "eva_patient_portal_self_registration_status":
        return { accountOnly: false, clinicLinkPending: false, externalEffects: false };
      case "eva_clinic_patient_readiness":
        return {
          status: "READY_TO_REQUEST",
          beneficiaryClientId: CLIENT_ID,
          authLinked: true,
          identityPresent: true,
          providerVerified: true,
          providerConfigured: true,
          trialAvailable: tipo.degustacao === true,
          paidBenefitRecorded: false,
          canRequest: true,
          eligibilityConfirmed: false,
          externalEffects: false,
        };
      case "eva_client_health_snapshot":
        return {
          ...SCOPE,
          beneficiaryClientId: CLIENT_ID,
          snapshotClass: "EVA_CLIENT_HEALTH",
          accessRole: tipo.dependente ? "DEPENDENT" : "HOLDER",
          canViewPayments: !tipo.dependente,
          relationships: [],
          entitlements: [],
          appointmentRequests: [],
          appointments: [],
          clinicalDataBoundary: "MINIMUM_OPERATIONAL_ONLY",
          externalEffects: false,
          generatedAt: new Date().toISOString(),
        };
      case "eva_client_payment_snapshot":
        return {
          snapshotClass: "EVA_CLIENT_PAYMENTS",
          ...SCOPE,
          open: tipo.pix
            ? [
                {
                  installmentNumber: 1,
                  dueDate: "2026-10-01",
                  amountCents: 3990,
                  status: "overdue",
                  paymentUrl: "https://www.asaas.com/i/sintetico",
                  reusedExistingCharge: false,
                },
              ]
            : [],
          paid: [],
          externalEffects: false,
          generatedAt: new Date().toISOString(),
        };
      case "eva_patient_plan_self_context":
        return {
          plans: [],
          contracts: [],
          identityRequired: false,
          dependent: tipo.dependente === true,
          externalEffects: false,
        };
      case "eva_patient_plan_financial_context": {
        const f = tipo.financeiro;
        return {
          role: f?.role ?? "holder",
          contractId: null,
          financialStatus: f?.status ?? "PENDENTE",
          coverageUntil: f?.coverageUntil ?? null,
          canConsultPaid: f?.canConsultPaid === true,
          contracts: [],
          ...(f?.billingMode ? { billingMode: f.billingMode } : {}),
          externalEffects: false,
        };
      }
      case "eva_patient_clinic_trial_eligibility":
        return {
          eligible: tipo.degustacao === true,
          trialAvailable: tipo.degustacao === true,
          providerPlanId: 207,
          externalEffects: false,
        };
      case "eva_patient_sales_proposals":
        return { proposals: [] };
      case "eva_patient_plan_claim_dependent":
        return { claimed: false, externalEffects: false };
      case "eva_patient_plan_contract_terms":
        return { contracts: [] };
      case "eva_patient_plan_change_context":
      case "eva_patient_plan_dependent_remove_context":
        return { enabled: false, externalEffects: false };
      default:
        return {};
    }
  };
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
    if (url.origin !== PATIENT_ORIGIN) {
      inesperados.push(`${request.method()} ${url.origin}${url.pathname}`);
      return route.abort();
    }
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
      const corpo = (request.postDataJSON() ?? {}) as { kind?: string; name?: string };
      return json({ data: corpo.kind === "rpc" ? rpc(String(corpo.name)) : {} });
    }
    if (url.pathname.startsWith("/api/")) {
      inesperados.push(`${request.method()} ${url.pathname}`);
      return json({ error: "not_found" }, 404);
    }
    if (request.method() === "GET") {
      // Fechar a página com um pedido em voo descarta a resposta; não é falha do portal.
      try {
        const response = await route.fetch({
          url: new URL(url.pathname + url.search, loopback).href,
          maxRedirects: 0,
        });
        return await route.fulfill({ response });
      } catch {
        return route.abort().catch(() => undefined);
      }
    }
    inesperados.push(`${request.method()} ${url.pathname}`);
    return route.abort();
  });
  await page.goto(`${PATIENT_ORIGIN}/cliente/saude`);
  return { erros, inesperados };
}
const semRolagemLateral = (page: Page) =>
  page.evaluate(
    () => document.documentElement.scrollWidth - document.documentElement.clientWidth <= 0,
  );
const botaoConsulta = (page: Page) => page.getByTestId("patient-emergency-start");

test.describe("[PAC-3x] Cada tipo de paciente vê a tela certa", () => {
  test("[PAC-30] titular pagante: consulta disponível no plano", async ({
    page,
    baseURL,
  }, info) => {
    const { erros } = await abrirComo(page, baseURL, info.project.name, TIPOS.pagante);
    await expect(page.getByText("Pronto atendimento disponível no plano")).toBeVisible();
    await expect(botaoConsulta(page)).toBeVisible();
    await expect(page.getByText("Contrate um plano para usar")).toHaveCount(0);
    expect(await semRolagemLateral(page)).toBe(true);
    expect(erros).toEqual([]);
  });

  test("[PAC-31] dependente: usa o plano do titular e não vê o Financeiro", async ({
    page,
    baseURL,
  }, info) => {
    await abrirComo(page, baseURL, info.project.name, TIPOS.dependente);
    await expect(page.getByText("Plano de dependente")).toBeVisible();
    await expect(page.getByText("Pronto atendimento disponível no plano")).toBeVisible();
    await expect(page.getByRole("button", { name: "Financeiro" })).toHaveCount(0);
    expect(await semRolagemLateral(page)).toBe(true);
  });

  test("[PAC-31b] dependente com titular em atraso: sem consulta e sem oferta de plano", async ({
    page,
    baseURL,
  }, info) => {
    await abrirComo(page, baseURL, info.project.name, TIPOS.dependenteSemCobertura);
    await expect(page.getByText("Plano do titular sem cobertura agora")).toBeVisible();
    await expect(botaoConsulta(page)).toHaveCount(0);
    await expect(page.getByRole("button", { name: "Escolher um plano" })).toHaveCount(0);
  });

  test("[PAC-32] cortesia: consulta disponível, sem cobrança", async ({ page, baseURL }, info) => {
    await abrirComo(page, baseURL, info.project.name, TIPOS.cortesia);
    await expect(page.getByText("Pronto atendimento disponível no plano")).toBeVisible();
    await expect(page.getByText("Pagamento do plano em atraso")).toHaveCount(0);
  });

  test("[PAC-33] degustação: uma consulta gratuita", async ({ page, baseURL }, info) => {
    await abrirComo(page, baseURL, info.project.name, TIPOS.degustacao);
    await expect(page.getByText("Uma consulta gratuita")).toBeVisible();
    await expect(botaoConsulta(page)).toBeVisible();
  });

  for (const [id, chave] of [
    ["PAC-34", "inadimplente"],
    ["PAC-35", "suspenso"],
  ] as const)
    test(`[${id}] ${chave}: sem consulta, aviso de atraso e PIX da parcela em aberto`, async ({
      page,
      baseURL,
    }, info) => {
      await abrirComo(page, baseURL, info.project.name, TIPOS[chave]);
      await expect(page.getByText("Pagamento do plano em atraso").first()).toBeVisible();
      await expect(botaoConsulta(page)).toHaveCount(0);
      await page.getByRole("button", { name: "Abrir Financeiro" }).first().click();
      await expect(page.getByRole("link", { name: "Pagar parcela 1 com PIX" })).toHaveAttribute(
        "href",
        "https://www.asaas.com/i/sintetico",
      );
      expect(await semRolagemLateral(page)).toBe(true);
    });

  test("[PAC-36] cancelado: sem consulta e oferta para contratar de novo", async ({
    page,
    baseURL,
  }, info) => {
    await abrirComo(page, baseURL, info.project.name, TIPOS.cancelado);
    await expect(page.getByText("Contrate um plano para usar")).toBeVisible();
    await expect(page.getByRole("button", { name: "Escolher um plano" })).toBeVisible();
    await expect(botaoConsulta(page)).toHaveCount(0);
  });

  test("[PAC-37] oportunidade: sem consulta e oferta de plano", async ({ page, baseURL }, info) => {
    await abrirComo(page, baseURL, info.project.name, TIPOS.oportunidade);
    await expect(page.getByText("Contrate um plano para usar")).toBeVisible();
    await expect(page.getByRole("button", { name: "Escolher um plano" })).toBeVisible();
    await expect(botaoConsulta(page)).toHaveCount(0);
    await expect(page.getByText("Uma consulta gratuita")).toHaveCount(0);
  });
});
