// Local visual fixture only. Answers the patient BFF (`/api/patient-auth/*`) from
// fictitious, in-memory data so the native patient screens render without a
// server, Supabase, LSX, Asaas or WhatsApp. Never imported by the application.
import { PATIENT_PRIVACY_POLICY } from "../../../src/lib/patient-privacy-policy";
import { PATIENT_TERMS_OF_USE } from "../../../src/lib/patient-terms-of-use";
import { fixturePix } from "./pix-fixture";

export type FixtureScenario =
  | "anon"
  | "locked"
  | "pinless"
  | "trial"
  | "paid"
  | "none"
  | "overdue"
  | "account-only"
  | "error"
  | "dependent"
  | "proposal"
  | "privacy"
  | "terms"
  | "loading"
  | "phone"
  | "pix"
  | "remembered"
  | "signup"
  | "signup-session"
  | "trial-signup";

const SCENARIOS: FixtureScenario[] = [
  "anon",
  "locked",
  "pinless",
  "trial",
  "paid",
  "none",
  "overdue",
  "account-only",
  "error",
  "dependent",
  "proposal",
  "privacy",
  "terms",
  "loading",
  "phone",
  "pix",
  "remembered",
  // Sign-up wizard: "signup" starts anonymous and walks the whole flow;
  // "signup-session" is the account just created (PIN, Política, Termos);
  // "trial-signup" is the home right after it, first free consultation active.
  "signup",
  "signup-session",
  "trial-signup",
];
const KEY = "eva-patient-fixture-scenario";

export function fixtureScenario(): FixtureScenario {
  const fromUrl = new URLSearchParams(window.location.search).get("s");
  if (fromUrl && (SCENARIOS as string[]).includes(fromUrl)) {
    window.sessionStorage.setItem(KEY, fromUrl);
    return fromUrl as FixtureScenario;
  }
  const saved = window.sessionStorage.getItem(KEY);
  return saved && (SCENARIOS as string[]).includes(saved) ? (saved as FixtureScenario) : "paid";
}

const ids = {
  empresa: "00000000-0000-4000-8000-000000000001",
  product: "00000000-0000-4000-8000-000000000002",
  patient: "00000000-0000-4000-8000-000000000003",
  contract: "00000000-0000-4000-8000-000000000004",
};
const future = new Date(Date.now() + 1000 * 60 * 60 * 24 * 24).toISOString();
const nextDue = new Date(Date.now() + 1000 * 60 * 60 * 24 * 12).toISOString().slice(0, 10);

// The sign-up walk-through ("signup") changes the session as the patient goes.
const signup = {
  state: "anonymous" as "anonymous" | "account" | "pin",
  privacy: false,
  terms: false,
};
const signupDone = (scenario: FixtureScenario) =>
  scenario === "trial-signup" || (scenario === "signup" && signup.state === "pin");

function session(scenario: FixtureScenario) {
  if (scenario === "anon" || (scenario === "signup" && signup.state === "anonymous"))
    return { enabled: true, state: "anonymous" };
  if (scenario === "locked") return { enabled: true, state: "locked", pinConfigured: true };
  // Signed in with the e-mail code of an old account without a phone.
  if (scenario === "phone") return { enabled: true, state: "phone_required" };
  return {
    enabled: true,
    state: "authenticated",
    pinConfigured:
      scenario !== "pinless" &&
      scenario !== "signup-session" &&
      !(scenario === "signup" && signup.state !== "pin"),
    unlockedUntil: new Date(Date.now() + 1000 * 60 * 60).toISOString(),
    user: {
      id: "visual-fixture",
      fullName: "Maria Exemplo",
      user_metadata: { full_name: "Maria Exemplo" },
      phone: "+5541999990000",
    },
  };
}

function financial(scenario: FixtureScenario) {
  // Degustação granted at the end of the sign-up (20261028100000): PAGANTE by the trial.
  if (signupDone(scenario)) {
    const lastDay = new Date(Date.now() + 1000 * 60 * 60 * 24 * 29).toISOString().slice(0, 10);
    return {
      role: "holder",
      contractId: null,
      financialStatus: "PAGANTE",
      coverageUntil: future,
      canConsultPaid: true,
      contracts: [],
      planLabel: "Degustação: 1 consulta grátis",
      billingMode: "TRIAL",
      degustacaoId: "00000000-0000-4000-8000-000000000030",
      trialKind: "CONSULTA",
      trialStatus: "ATIVA",
      trialLastDay: lastDay,
      trialConsultationsLeft: 1,
    };
  }
  const paying = scenario === "paid" || scenario === "remembered";
  // "pix": overdue first installment whose PIX was never issued ("Gerar PIX").
  const overdue = scenario === "overdue" || scenario === "pix";
  const contractId = paying || overdue ? ids.contract : null;
  return {
    role: scenario === "dependent" ? "dependent" : "holder",
    contractId: scenario === "dependent" ? null : contractId,
    financialStatus:
      paying || scenario === "dependent" ? "PAGANTE" : overdue ? "ATRASADO" : "PENDENTE",
    coverageUntil: paying || scenario === "dependent" ? future : null,
    canConsultPaid: paying || scenario === "dependent",
    contracts: contractId
      ? [
          {
            contractId,
            planCode: "DUAL",
            status: scenario === "pix" ? "active" : "ACTIVE",
            financialStatus: paying ? "PAGANTE" : "ATRASADO",
            amountCents: 5990,
            coverageUntil: paying ? future : null,
            nextDueDate: nextDue,
            paymentUrl: scenario === "overdue" ? "https://www.asaas.com/i/fixture" : null,
            dependentSlots: [{ slotNo: 1, claimed: true }],
          },
        ]
      : [],
  };
}

function rpc(scenario: FixtureScenario, name: string, args: Record<string, unknown>) {
  const ctx = { empresaId: ids.empresa, productId: ids.product, beneficiaryClientId: ids.patient };
  switch (name) {
    case "eva_patient_privacy_policy_status":
      return {
        accepted:
          scenario !== "privacy" &&
          scenario !== "signup-session" &&
          !(scenario === "signup" && !signup.privacy),
        versionId: PATIENT_PRIVACY_POLICY.versionId,
        contentSha256: PATIENT_PRIVACY_POLICY.contentSha256,
      };
    case "eva_patient_terms_status":
      return {
        accepted:
          scenario !== "terms" &&
          scenario !== "signup-session" &&
          !(scenario === "signup" && !signup.terms),
        versionId: PATIENT_TERMS_OF_USE.versionId,
        contentSha256: PATIENT_TERMS_OF_USE.contentSha256,
      };
    case "eva_clinic_patient_self_context":
      if (scenario === "error") throw new Error("patient_operation_failed");
      return { contexts: scenario === "account-only" ? [] : [ctx], externalEffects: false };
    case "eva_patient_portal_self_registration_status":
      return { accountOnly: true, clinicLinkPending: true, externalEffects: false };
    case "eva_clinic_patient_readiness":
      return {
        status: "READY_TO_REQUEST",
        beneficiaryClientId: args.p_beneficiary_client_id ?? ids.patient,
        authLinked: true,
        identityPresent: true,
        providerVerified: true,
        providerConfigured: true,
        trialAvailable: scenario === "trial",
        paidBenefitRecorded:
          scenario === "paid" || scenario === "remembered" || scenario === "dependent",
        sessionStatus: null,
        canRequest: true,
        eligibilityConfirmed: false,
        externalEffects: false,
      };
    case "eva_client_health_snapshot":
      return {
        snapshotClass: "EVA_CLIENT_HEALTH",
        ...ctx,
        beneficiaryClientId: args.p_beneficiary_client_id ?? ids.patient,
        accessRole: scenario === "dependent" ? "DEPENDENT" : "HOLDER",
        canViewPayments: scenario !== "dependent",
        responsibleClientId: ids.patient,
        relationships:
          scenario === "dependent" || signupDone(scenario)
            ? []
            : [{ beneficiary_client_id: "00000000-0000-4000-8000-000000000010" }],
        entitlements: [{ status: "ACTIVE" }],
        appointmentRequests:
          scenario === "none" || scenario === "trial" || signupDone(scenario)
            ? []
            : [
                {
                  id: "r1",
                  requested_specialty: "Nutrição",
                  requested_date: "2026-11-04",
                  requested_time: "14:30",
                  status: "AWAITING_PROVIDER_RECHECK",
                },
                {
                  id: "r3",
                  requested_specialty: "Dermatologia",
                  requested_date: "2026-11-05",
                  requested_time: "09:00",
                  status: "AVAILABILITY_CONFIRMED",
                },
                {
                  id: "r2",
                  requested_specialty: "Psicologia",
                  requested_date: "2026-10-12",
                  requested_time: "10:00",
                  status: "CONFIRMED",
                },
              ],
        appointments: [],
        clinicalDataBoundary: "MINIMUM_OPERATIONAL_ONLY",
        externalEffects: false,
        generatedAt: new Date().toISOString(),
      };
    case "eva_client_payment_snapshot":
      return {
        snapshotClass: "EVA_CLIENT_PAYMENTS",
        open:
          scenario === "pix"
            ? [
                {
                  installmentNumber: 1,
                  dueDate: nextDue,
                  amountCents: 5990,
                  status: "overdue",
                  paymentUrl: null,
                },
              ]
            : scenario === "overdue"
              ? [
                  {
                    installmentNumber: 3,
                    dueDate: "2026-10-10",
                    amountCents: 5990,
                    status: "overdue",
                    paymentUrl: "https://www.asaas.com/i/fixture",
                  },
                ]
              : [],
        paid: signupDone(scenario)
          ? []
          : [
              { installmentNumber: 2, amountCents: 5990, paidAt: "2026-09-10" },
              { installmentNumber: 1, amountCents: 5990, paidAt: "2026-08-10" },
            ],
        externalEffects: false,
      };
    case "eva_patient_plan_self_context":
      return {
        plans: [
          ["INDIVIDUAL", 3990, 1, 0],
          ["DUAL", 5990, 2, 1],
          ["FAMILY", 8990, 3, 2],
        ].map(([planCode, amountCents, totalLives, dependentSlots]) => ({
          planCode,
          amountCents,
          totalLives,
          dependentSlots,
          available: true,
          approvalVersion: "fixture",
        })),
        contracts: [],
        dependent: scenario === "dependent",
        identityRequired: false,
        externalEffects: false,
      };
    case "eva_patient_plan_financial_context":
      return financial(scenario);
    case "eva_patient_clinic_trial_signup_grant":
      return {
        outcome: "GRANTED",
        status: "ATIVA",
        effectiveStatus: "ATIVA",
        kind: "CONSULTA",
        consultations: 1,
        label: "Degustação: 1 consulta grátis",
        externalEffects: false,
      };
    case "eva_patient_clinic_trial_eligibility":
      return {
        eligible: scenario === "trial" || scenario === "account-only",
        trialAvailable: scenario === "trial" || scenario === "account-only",
        providerPlanId: 207,
        externalEffects: false,
      };
    case "eva_patient_sales_proposals":
      return {
        proposals:
          scenario === "proposal"
            ? [
                {
                  proposalId: "00000000-0000-4000-8000-000000000020",
                  status: "SENT",
                  planCode: "FAMILY",
                  amountCents: 8990,
                  totalLives: 3,
                  sellerName: "Consultor MobiMedical",
                  expiresAt: future,
                },
              ]
            : [],
      };
    case "eva_patient_plan_contract_terms":
      return { contracts: [] };
    case "eva_patient_plan_claim_dependent":
      return { claimed: false, externalEffects: false };
    case "eva_patient_plan_upgrade_context":
      return {
        enabled: true,
        currentPlanCode: "DUAL",
        currentTotalLives: 2,
        currentMonthlyCents: 5990,
        today: new Date().toISOString().slice(0, 10),
        cycleEnd: nextDue,
        options: [
          {
            planCode: "FAMILY",
            totalLives: 3,
            monthlyCents: 8990,
            prorataCents: 1200,
            allowed: true,
            reason: null,
          },
        ],
        pending: null,
        externalEffects: false,
      };
    case "eva_patient_plan_annual_context":
      return {
        enabled: true,
        currentPlanCode: "DUAL",
        today: new Date().toISOString().slice(0, 10),
        options: [
          {
            planCode: "DUAL",
            kind: "RENEWAL",
            totalLives: 2,
            monthlyCents: 5990,
            annualCents: 57504,
            savingsCents: 14376,
            prorataCents: 0,
            totalCents: 57504,
            blockStart: nextDue,
            blockEnd: "2027-11-07",
            allowed: true,
            reason: null,
          },
        ],
        pending: null,
        externalEffects: false,
      };
    case "eva_patient_plan_change_context":
      return {
        enabled: true,
        currentPlanCode: "DUAL",
        effectiveOn: nextDue,
        fidelityEndsOn: "2027-08-10",
        options: [
          {
            planCode: "DUAL",
            amountCents: 5990,
            totalLives: 2,
            allowed: false,
            reason: "CURRENT_PLAN",
          },
          { planCode: "FAMILY", amountCents: 8990, totalLives: 3, allowed: true, reason: null },
          {
            planCode: "INDIVIDUAL",
            amountCents: 3990,
            totalLives: 1,
            allowed: false,
            reason: "FIDELITY_DOWNGRADE",
          },
        ],
        pending: null,
        externalEffects: false,
      };
    case "eva_patient_plan_dependent_remove_context":
      return { enabled: false, externalEffects: false };
    case "eva_clinic_paid_consultation_context":
      return consultationContext(String(args.p_request_id ?? ""));
    case "eva_patient_consultation_history":
      return { enabled: false, items: [], externalEffects: false };
    default:
      throw new Error("patient_operation_failed");
  }
}

// Paid specialist consultation (eva.clinic_paid_consultation), per request.
const paidConsultations = new Set<string>();
function consultationContext(requestId: string) {
  const base = {
    enabled: true,
    quoted: true,
    priceRule: "ESPECIALISTA",
    subscriber: true,
    payable: true,
    reason: null,
    externalEffects: false,
  };
  if (requestId === "r1")
    return paidConsultations.has("r1")
      ? {
          ...base,
          specialtyName: "Nutrição",
          label: "Consulta de Nutrição",
          amountCents: 6990,
          requestStatus: "AWAITING_PROVIDER_RECHECK",
          consultation: {
            consultationId: "c1",
            status: "AWAITING_PAYMENT",
            amountCents: 6990,
            paymentUrl: "https://www.asaas.com/i/fixture-consulta",
          },
        }
      : {
          ...base,
          specialtyName: "Nutrição",
          label: "Consulta de Nutrição",
          amountCents: 6990,
          requestStatus: "AWAITING_PROVIDER_RECHECK",
          consultation: null,
        };
  if (requestId === "r3")
    return {
      ...base,
      specialtyName: "Dermatologia",
      label: "Consulta de Dermatologia",
      amountCents: 9990,
      requestStatus: "AVAILABILITY_CONFIRMED",
      consultation: { consultationId: "c3", status: "PAID", amountCents: 9990, paymentUrl: null },
    };
  return { enabled: true, quoted: false, externalEffects: false };
}

/** Edge functions behind the proxy (checkout, consultation PIX). Nothing is charged. */
function edgeFunction(name: string, args: Record<string, unknown>) {
  if (name === "eva-clinic-catalog") return { data: catalog(args) };
  if (name === "eva-patient-plan-checkout") {
    if (typeof args.consultation_request_id === "string") {
      paidConsultations.add(args.consultation_request_id);
      return {
        data: {
          status: "CREATED",
          consultationId: "c1",
          amountCents: 6990,
          paymentUrl: "https://www.asaas.com/i/fixture-consulta",
          pix: fixturePix(),
          benefitActivated: false,
        },
      };
    }
    return {
      data: {
        status: "CREATED",
        paymentUrl: "https://www.asaas.com/i/fixture-plano",
        pix: fixturePix(),
        benefitActivated: false,
      },
    };
  }
  return null;
}

/** /api/patient-public/plans: the approved catalogue, fictitious here. */
const PUBLIC_PLANS = {
  plans: [
    { planCode: "INDIVIDUAL", amountCents: 3990, totalLives: 1 },
    { planCode: "DUAL", amountCents: 5990, totalLives: 2 },
    { planCode: "FAMILY", amountCents: 8990, totalLives: 3 },
    { planCode: "FAMILY_PLUS_1", amountCents: 10990, totalLives: 4 },
    { planCode: "FAMILY_PLUS_2", amountCents: 12990, totalLives: 5 },
    { planCode: "COMPANY_1", amountCents: 3990, totalLives: 1 },
    { planCode: "COMPANY_2", amountCents: 7980, totalLives: 2 },
    { planCode: "COMPANY_3", amountCents: 11970, totalLives: 3 },
    { planCode: "COMPANY_4", amountCents: 15960, totalLives: 4 },
  ],
  noindex: true,
};

function catalog(body: Record<string, unknown>) {
  return {
    ok: true,
    result:
      body.action === "specialties"
        ? [
            { id: "1", name: "Psicologia" },
            { id: "2", name: "Nutrição" },
            { id: "3", name: "Cardiologia" },
            { id: "4", name: "Dermatologia" },
          ]
        : body.action === "business_days"
          ? ["2026-11-03", "2026-11-04", "2026-11-05"]
          : body.action === "available_times"
            ? ["09:00", "10:30", "14:30", "16:00"]
            : [{ id: "7", name: "Profissional de demonstração", is_real: true }],
  };
}

function json(body: unknown, status = 200) {
  return new Response(JSON.stringify(body), {
    status,
    headers: { "content-type": "application/json" },
  });
}

export function installPatientFetchFixture(scenario: FixtureScenario) {
  const original = window.fetch.bind(window);
  window.fetch = async (input, init) => {
    const url = typeof input === "string" ? input : input instanceof URL ? input.href : input.url;
    const path = new URL(url, window.location.origin).pathname;
    if (path === "/api/patient-public/plans") {
      if (new URLSearchParams(window.location.search).get("planos") === "erro")
        return json({ error: "plans_unavailable" }, 503);
      await new Promise((resolve) => setTimeout(resolve, 120));
      return json(PUBLIC_PLANS);
    }
    if (!path.startsWith("/api/patient-auth/")) return original(input, init);
    const route = path.slice("/api/patient-auth".length);
    const body = init?.body ? (JSON.parse(String(init.body)) as Record<string, unknown>) : {};
    // "loading" keeps the clinical data pending forever (legal gates still answer).
    if (
      scenario === "loading" &&
      route === "/proxy" &&
      !/_(privacy_policy|terms)_status$/.test(String(body.name ?? ""))
    )
      return new Promise<Response>(() => {});
    await new Promise((resolve) => setTimeout(resolve, 120));
    if (route === "/session") return json(session(scenario));
    if (route === "/profile") return json({ email: "maria@exemplo.com" });
    if (route === "/company/requests") return json({ requests: [] });
    if (route === "/first-access/session") return json({ state: "unavailable" });
    // Sign-up wizard: nothing leaves the machine; any 6-digit code and PIN work.
    if (route === "/registration/start")
      return json({ accepted: true, challenge: "fixture.signup-challenge" }, 202);
    if (route === "/registration/complete") {
      signup.state = "account";
      return json({ ...session("signup-session"), completed: true });
    }
    if (route === "/pin") {
      signup.state = "pin";
      return json(session("paid"));
    }
    if (route === "/privacy/accept" || route === "/terms/accept") {
      signup[route === "/privacy/accept" ? "privacy" : "terms"] = true;
      return json({ accepted: true, acceptedAt: new Date().toISOString() });
    }
    if (route === "/company/lookup")
      return json({
        reference: {
          cnpj: String(body.cnpj ?? ""),
          companyName: "Empresa Exemplo Ltda",
          tradeName: "Exemplo",
          address: "Rua Um, 10",
          municipality: "Curitiba",
          uf: "PR",
          cep: "80000000",
          source: "YATTA_COFRE_CNPJ",
          referenceOnly: true,
        },
      });
    if (route === "/pin/login" || route === "/otp/request" || route === "/otp/verify")
      return json({ error: "Esta é uma prévia visual: nenhum acesso real é feito." }, 400);
    if (route === "/proxy") {
      try {
        const name = String(body.name ?? "");
        const args = (body.args ?? {}) as Record<string, unknown>;
        if (body.kind === "function") {
          const answer = edgeFunction(name, args);
          return answer ? json(answer) : json({ error: "patient_operation_failed" }, 400);
        }
        // Preparing the pronto atendimento stays pending, so the preview shows
        // "Preparando seu acesso…" and never reaches a clinic.
        if (
          name === "eva_patient_clinic_paid_prepare" ||
          name === "eva_patient_clinic_trial_prepare"
        )
          return new Promise<Response>(() => {});
        return json({ data: rpc(scenario, name, args) });
      } catch (failure) {
        return json({ error: failure instanceof Error ? failure.message : "failed" }, 400);
      }
    }
    return json({ error: "patient_operation_failed" }, 400);
  };
}
