import { createHash, randomUUID } from "node:crypto";
import { readFileSync } from "node:fs";
import { expect, test, type Page } from "./network-guard";
import { PATIENT_PRIVACY_POLICY } from "../../src/lib/patient-privacy-policy";
import { PATIENT_TERMS_OF_USE } from "../../src/lib/patient-terms-of-use";
import {
  parseWhatsAppPatientRegistrationHandoff,
  signPatientFirstAccessChallenge,
} from "../../supabase/functions/_shared/whatsapp-patient-registration";
import { resolvePatientOrigin } from "../../supabase/functions/_shared/patient-origin";
import { createAsaasWebhookHandler } from "../../supabase/functions/_shared/asaas-webhook-handler";
import { syncClinicFinancialPlan } from "../../supabase/functions/_shared/clinic-financial-plan-sync";
import { provisionClinicalTrial } from "../../supabase/functions/_shared/clinic-trial-provisioning";
import { createEmergencyConsultation } from "../../supabase/functions/_shared/mobmedical";
import {
  createFakeLsx,
  LSX_ORIGIN,
  LSX_PLAN_ID,
  PLAN_CATALOG,
  SYNTHETIC_PIX_PNG,
  syntheticPixCopyPaste,
  withLsxFetch,
  type LsxPatient,
  type PlanCode,
} from "./mobimedical-sale-fakes";

// End-to-end MobiMedical sale, from the WhatsApp lead to the LSX video link:
//
//   WhatsApp agent marker -> signed /entrada-clinica link -> limited first
//   access -> portal sign-up -> PIN -> plan choice -> Asaas PIX -> Asaas
//   webhook -> plan active -> paid pronto atendimento -> LSX sync -> video link.
//
// The browser runs the real patient bundle on the real patient hostname. Every
// request to that host is answered here by a stateful synthetic patient BFF;
// nothing reaches Supabase, Asaas, LSX or WhatsApp. Where EVA has pure modules
// (link signing, Asaas webhook handler, LSX financial sync and emergency
// client) the synthetic BFF calls them for real, so their regressions fail here.
test.use({ bypassCSP: true });

const PATIENT_ORIGIN = resolvePatientOrigin(undefined);
const FIRST_ACCESS_SECRET = "synthetic-first-access-secret-never-deployed";
const ASAAS_WEBHOOK_TOKEN = "synthetic-asaas-webhook-token";
const ASAAS_CONTEXT = {
  empresaId: "11111111-1111-4111-8111-111111111111",
  accountRef: "asaas-synthetic-account",
};
const SCOPE = {
  empresaId: ASAAS_CONTEXT.empresaId,
  productId: "22222222-2222-4222-8222-222222222222",
};
const LSX_CONFIG = { base: LSX_ORIGIN, token: "lsx-synthetic-token" };
const HOLDER = {
  fullName: "Maria Synthetica da Silva",
  cpf: "52998224725",
  phone: "41992345678",
  pin: "4831",
  limitedPin: "7319",
};
// Valid CPFs, distinct from the holder, for the Familiar + 1 pessoa slots.
const DEPENDENT_CPFS = ["11144477735", "39053344705", "15350946056"];
// Dependente exige celular; o do titular vale para quem não tem (menor).
const DEPENDENT_PHONES = ["41992345678", "11987654321", "21991234567"];

type Journey = {
  name: string;
  planCode: PlanCode;
  radio: RegExp;
  dependentCpfs: string[];
  /** A patient the team registered in LSX before EVA (no EVA markers). */
  lsxPreRegistered: boolean;
  /** The free visit (degustação) is on offer before the plan is bought. */
  trialFirst?: boolean;
  /** Runs the whole journey on a 375px phone screen. */
  phone?: boolean;
};

const journeys: Journey[] = [
  {
    name: "Individual, new LSX patient",
    planCode: "INDIVIDUAL",
    radio: /^Individual — R\$ 39,90\/mês/,
    dependentCpfs: [],
    lsxPreRegistered: false,
  },
  {
    name: "Familiar + 1 pessoa, new LSX patient",
    planCode: "FAMILY_PLUS_1",
    radio: /^Familiar \+ 1 pessoa — R\$ 108,90\/mês/,
    dependentCpfs: DEPENDENT_CPFS,
    lsxPreRegistered: false,
  },
  {
    name: "Familiar + 1 pessoa on a 375px phone, new LSX patient",
    planCode: "FAMILY_PLUS_1",
    radio: /^Familiar \+ 1 pessoa — R\$ 108,90\/mês/,
    dependentCpfs: DEPENDENT_CPFS,
    lsxPreRegistered: false,
    phone: true,
  },
  {
    name: "Individual, patient already registered in LSX",
    planCode: "INDIVIDUAL",
    radio: /^Individual — R\$ 39,90\/mês/,
    dependentCpfs: [],
    lsxPreRegistered: true,
  },
];

/** The WhatsApp agent turn, reduced to what process-message does with it. */
async function whatsappLeadTurn() {
  const aiResponse =
    "Perfeito! Vou te enviar o link seguro para cadastro e escolha do plano.\nOPEN_EVA_PATIENT_REGISTRATION";
  const handoff = parseWhatsAppPatientRegistrationHandoff(aiResponse);
  expect(handoff.requested).toBe(true);
  expect(handoff.responseWithoutMarker).not.toContain("OPEN_EVA_PATIENT_REGISTRATION");
  // eva_patient_first_access_whatsapp_issue answers ISSUED with a challenge id.
  const challengeId = randomUUID();
  const challenge = await signPatientFirstAccessChallenge(challengeId, FIRST_ACCESS_SECRET);
  // Same text process-message sends; the source check below keeps them aligned.
  const message =
    "Pelo link abaixo você faz seu cadastro e a primeira consulta grátis, e depois pode escolher seu plano:\n" +
    `${PATIENT_ORIGIN}/entrada-clinica?challenge=${encodeURIComponent(challenge)}\n` +
    "O link é pessoal e expira em 20 minutos. Não envie CPF, senha ou dados de pagamento pelo WhatsApp.";
  return { challengeId, challenge, message };
}

function futureCoverage(days: number) {
  const until = new Date(Date.now() + days * 86_400_000);
  until.setUTCHours(3, 0, 0, 0); // São Paulo midnight, as the database stores it.
  return until.toISOString();
}

// Canonical events and client status of docs/eden/specs/eva-modelo-integrado-20261026.md.
type CanonicalEvent =
  | "lead.created"
  | "lead.owner_changed"
  | "trial.started"
  | "trial.ended"
  | "courtesy.granted"
  | "courtesy.revoked"
  | "payment.received"
  | "payment.overdue"
  | "status.changed"
  | "consultation.used";
type ClientStatus =
  | "DEGUSTACAO"
  | "CORTESIA"
  | "PAGANTE"
  | "DEPENDENTE"
  | "INADIMPLENTE"
  | "SUSPENSO"
  | "CANCELADO"
  | "OPORTUNIDADE";
type LedgerRow = {
  id: string;
  event_type: CanonicalEvent;
  aggregate_type: "client";
  aggregate_id: string;
  causation_id: string | null;
  payload: Record<string, unknown>;
};
/** Contract LSX map (private.eva_client_status_lsx_map): who is active in LSX. */
const LSX_ACTIVE: Record<ClientStatus, boolean> = {
  PAGANTE: true,
  DEPENDENTE: true,
  CORTESIA: true,
  DEGUSTACAO: true,
  INADIMPLENTE: true,
  SUSPENSO: false,
  CANCELADO: false,
  OPORTUNIDADE: false,
};

/** Stateful synthetic patient BFF for one journey. */
async function syntheticPatientBff(page: Page, baseURL: string | undefined, journey: Journey) {
  const loopback = new URL(baseURL ?? "");
  if (loopback.protocol !== "http:" || loopback.hostname !== "127.0.0.1")
    throw new Error("The sale journey requires the loopback test server.");
  const lead = await whatsappLeadTurn();
  const userId = randomUUID();
  const clientId = randomUUID();
  const preRegistered: LsxPatient[] = journey.lsxPreRegistered
    ? [
        {
          id: 9001,
          cpf: HOLDER.cpf,
          name: "MARIA SYNTHETICA DA SILVA",
          phone: `55${HOLDER.phone}`,
          plan_id: null,
          plan_expiry_date: null,
          tags: [],
          extra_fields: {},
          status: "INACTIVE",
          is_holder: true,
          holder_cpf: null,
        },
      ]
    : [];
  const lsx = createFakeLsx(preRegistered);
  const plan = PLAN_CATALOG.find((item) => item.planCode === journey.planCode)!;

  const state = {
    session: "anonymous" as "anonymous" | "registered" | "pin",
    limited: null as null | { pinConfigured: boolean; unlocked: boolean; firstName?: string },
    redeemedCpf: null as string | null,
    registrationChallenge: null as string | null,
    identity: null as null | { fullName: string; cpf: string; phone: string },
    contract: null as null | {
      contractId: string;
      idempotencyKey: string;
      paymentId: string;
      paymentUrl: string;
      copyPaste: string;
      dependentCpfs: string[];
      financialStatus: "PENDENTE" | "PAGANTE";
      coverageUntil: string | null;
      nextDueDate: string;
    },
    asaasEvents: new Map<string, Record<string, unknown>>(),
    paidSync: null as null | { syncId: string; version: string },
    trial: null as null | { trialId: string; used: boolean },
    clinicLinked: false,
    ledger: [] as LedgerRow[],
    status: null as ClientStatus | null,
  };
  // The contract's status precedence for the states this BFF holds;
  // public.eva_client_status is the only real implementation.
  const deriveStatus = (): ClientStatus | null =>
    state.contract?.financialStatus === "PAGANTE"
      ? "PAGANTE"
      : state.trial && !state.trial.used
        ? "DEGUSTACAO"
        : state.trial
          ? // A free visit that ended unpaid is an opportunity, never CANCELADO.
            "OPORTUNIDADE"
          : null;
  /** Appends a canonical event and, when the status moved, its status.changed. */
  const emit = (eventType: CanonicalEvent, payload: Record<string, unknown>) => {
    const row: LedgerRow = {
      id: randomUUID(),
      event_type: eventType,
      aggregate_type: "client",
      aggregate_id: clientId,
      causation_id: null,
      payload: { empresa_id: SCOPE.empresaId, client_id: clientId, ...payload },
    };
    state.ledger.push(row);
    const next = deriveStatus();
    if (next === state.status) return;
    state.ledger.push({
      id: randomUUID(),
      event_type: "status.changed",
      aggregate_type: "client",
      aggregate_id: clientId,
      causation_id: row.id,
      payload: {
        empresa_id: SCOPE.empresaId,
        client_id: clientId,
        status_before: state.status,
        status_after: next,
        source: "eva_client_status",
      },
    });
    state.status = next;
  };
  const calls = {
    registrationStart: [] as Record<string, unknown>[],
    registrationComplete: [] as Record<string, unknown>[],
    checkout: [] as Record<string, unknown>[],
    paidPrepare: 0,
    trialPrepare: 0,
    emergency: [] as Record<string, unknown>[],
    unmockedRpc: [] as string[],
    unexpected: [] as string[],
  };

  const sessionBody = () =>
    state.session === "anonymous"
      ? { enabled: true, state: "anonymous" }
      : {
          enabled: true,
          state: "authenticated",
          pinConfigured: state.session === "pin",
          unlockedUntil: new Date(Date.now() + 15 * 60_000).toISOString(),
          user: {
            id: userId,
            fullName: state.identity?.fullName,
            user_metadata: { full_name: state.identity?.fullName },
          },
        };
  const limitedBody = () => ({
    state: "onboarding",
    limited: true,
    pinConfigured: state.limited!.pinConfigured,
    unlocked: state.limited!.unlocked,
    expiresAt: new Date(Date.now() + 20 * 60_000).toISOString(),
    ...(state.limited!.firstName ? { firstName: state.limited!.firstName } : {}),
  });

  const financialContext = () => {
    const contract = state.contract;
    const paid = contract?.financialStatus === "PAGANTE";
    return {
      role: "holder",
      contractId: contract?.contractId ?? null,
      financialStatus: contract?.financialStatus ?? "PENDENTE",
      coverageUntil: contract?.coverageUntil ?? null,
      canConsultPaid: paid,
      contracts: contract
        ? [
            {
              contractId: contract.contractId,
              planCode: journey.planCode,
              status: "active",
              financialStatus: contract.financialStatus,
              amountCents: plan.amountCents,
              coverageUntil: contract.coverageUntil,
              nextDueDate: contract.nextDueDate,
              paymentUrl: paid ? null : contract.paymentUrl,
              dependentSlots: paid
                ? contract.dependentCpfs.map((_, index) => ({ slotNo: index + 1, claimed: false }))
                : [],
            },
          ]
        : [],
    };
  };
  const planContext = () => ({
    plans: PLAN_CATALOG.map((item) => ({ ...item, available: true, approvalVersion: "e2e-v1" })),
    contracts: state.contract
      ? [
          {
            contractId: state.contract.contractId,
            planCode: journey.planCode,
            status: "active",
            dependentSlots: plan.dependentSlots,
          },
        ]
      : [],
    identityRequired: false,
    externalEffects: false,
  });
  const clinicScope = () => ({ ...SCOPE, beneficiaryClientId: clientId });

  const rpc = (name: string, args: Record<string, unknown>): unknown => {
    switch (name) {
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
      // eva.clinic_trial_signup OFF (20261028100000): the free visit stays the old 207 path.
      case "eva_patient_clinic_trial_signup_grant":
        return { outcome: "DISABLED", externalEffects: false };
      case "eva_clinic_patient_self_context":
        return { externalEffects: false, contexts: state.clinicLinked ? [clinicScope()] : [] };
      case "eva_patient_portal_self_registration_status":
        return { accountOnly: true, clinicLinkPending: true, externalEffects: false };
      case "eva_clinic_patient_readiness":
        return {
          status: "READY_TO_REQUEST",
          beneficiaryClientId: clientId,
          authLinked: true,
          identityPresent: true,
          providerVerified: true,
          providerConfigured: true,
          trialAvailable: false,
          paidBenefitRecorded: state.contract?.financialStatus === "PAGANTE",
          canRequest: true,
          eligibilityConfirmed: false,
          externalEffects: false,
        };
      case "eva_client_health_snapshot":
        return {
          ...clinicScope(),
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
        };
      case "eva_patient_plan_self_context":
        return planContext();
      case "eva_patient_plan_financial_context":
        return financialContext();
      case "eva_patient_clinic_trial_eligibility": {
        // A buyer: the free visit is not on offer, so the sale goes through a plan.
        // A trial journey offers it once, until the free visit is prepared.
        const offered = journey.trialFirst === true && !state.trial;
        return {
          eligible: offered,
          trialAvailable: offered,
          providerPlanId: 207,
          externalEffects: false,
        };
      }
      case "eva_patient_clinic_trial_prepare": {
        expect(args).toEqual({ p_consent_accepted: true });
        if (journey.trialFirst !== true || state.trial?.used)
          throw Object.assign(new Error("patient_trial_unavailable"), { status: 409 });
        calls.trialPrepare += 1;
        if (!state.trial) {
          state.trial = { trialId: randomUUID(), used: false };
          // The trial preparation binds the account to its clinical client.
          state.clinicLinked = true;
          emit("trial.started", {
            trial_id: state.trial.trialId,
            kind: "CONSULTA",
            actor: "patient",
            source: "patient_portal",
          });
        }
        return {
          trialId: state.trial.trialId,
          status: "READY",
          empresaId: SCOPE.empresaId,
          productId: SCOPE.productId,
          clientId,
          providerPlanId: 207,
          externalEffects: false,
        };
      }
      case "eva_patient_sales_proposals":
        return { proposals: [] };
      case "eva_patient_plan_claim_dependent":
        return { claimed: false, externalEffects: false };
      case "eva_patient_plan_contract_terms":
        return { contracts: [] };
      case "eva_patient_plan_change_context":
      case "eva_patient_plan_dependent_remove_context":
        return { enabled: false, externalEffects: false };
      case "eva_patient_clinic_paid_prepare": {
        expect(args).toEqual({ p_consent_accepted: true });
        if (state.contract?.financialStatus !== "PAGANTE")
          throw Object.assign(new Error("patient_paid_unavailable"), { status: 409 });
        calls.paidPrepare += 1;
        // The paid preparation binds the account to its clinical client.
        state.clinicLinked = true;
        state.paidSync ??= {
          syncId: randomUUID(),
          version: createHash("sha256")
            .update(`${clientId}:${state.contract.coverageUntil}`)
            .digest("hex"),
        };
        return {
          syncId: state.paidSync.syncId,
          status: "READY",
          empresaId: SCOPE.empresaId,
          productId: SCOPE.productId,
          clientId,
          financialVersion: state.paidSync.version,
          externalEffects: false,
        };
      }
      default:
        calls.unmockedRpc.push(name);
        throw Object.assign(new Error("patient_operation_failed"), { status: 400 });
    }
  };

  const fn = async (name: string, args: Record<string, unknown>): Promise<unknown> => {
    if (name === "eva-patient-plan-checkout") {
      calls.checkout.push(args);
      expect(args).toMatchObject({ plan_code: journey.planCode });
      expect(String(args.idempotency_key)).toMatch(/^[0-9a-f-]{36}$/);
      if (!state.contract) {
        const contractId = randomUUID();
        const paymentId = `pay_${contractId.replace(/-/g, "").slice(0, 16)}`;
        state.contract = {
          contractId,
          idempotencyKey: String(args.idempotency_key),
          paymentId,
          paymentUrl: `https://www.asaas.com/i/${paymentId}`,
          copyPaste: syntheticPixCopyPaste(plan.amountCents, paymentId),
          dependentCpfs: (args.dependent_cpfs as string[]) ?? [],
          financialStatus: "PENDENTE",
          coverageUntil: null,
          nextDueDate: new Date().toISOString().slice(0, 10),
        };
      }
      return {
        status: "CREATED",
        paymentUrl: state.contract.paymentUrl,
        pix: {
          qrCodeBase64: SYNTHETIC_PIX_PNG,
          copyPaste: state.contract.copyPaste,
          expiresAt: new Date(Date.now() + 86_400_000).toISOString(),
        },
        benefitActivated: false,
      };
    }
    if (name === "eva-clinic-emergency-session" && args.trial_provisioning_id) {
      calls.emergency.push(args);
      const trial = state.trial;
      // eva_patient_clinic_trial_status + the trial provisioning claim, reduced.
      if (
        !trial ||
        trial.used ||
        args.trial_provisioning_id !== trial.trialId ||
        args.empresa_id !== SCOPE.empresaId ||
        args.product_id !== SCOPE.productId ||
        args.beneficiary_client_id !== clientId
      )
        throw Object.assign(new Error("clinic_benefit_unavailable"), { status: 403 });
      // Real EVA LSX trial provisioning (plan 207 + Degustação tag).
      await provisionClinicalTrial(
        lsx.fetcher as typeof fetch,
        LSX_CONFIG,
        {
          trialId: trial.trialId,
          name: state.identity!.fullName,
          cpf: state.identity!.cpf,
          phone: state.identity!.phone,
          providerPlanId: 207,
        },
        "provision",
      );
      const created = await withLsxFetch(lsx, () =>
        createEmergencyConsultation(
          { cpf: state.identity!.cpf, external_url: `${PATIENT_ORIGIN}/cliente/saude` },
          LSX_CONFIG,
        ),
      );
      emit("consultation.used", {
        session_id: created.consultation_code,
        access_kind: "TRIAL",
        source: "eva-clinic-emergency-session",
      });
      // The status leaves DEGUSTACAO on trial.ended, not on the consultation itself.
      trial.used = true;
      emit("trial.ended", {
        trial_id: trial.trialId,
        end_reason: "CONSULTA_USADA",
        source: "eva-clinic-emergency-session",
      });
      return {
        ok: true,
        status: "ACTIVE",
        attemptId: randomUUID(),
        consultationCode: created.consultation_code,
        sessionUrl: created.magic_link,
        created: created.created,
        reused: false,
        externalEffects: true,
      };
    }
    if (name === "eva-clinic-emergency-session") {
      calls.emergency.push(args);
      const sync = state.paidSync;
      const contract = state.contract;
      // eva_patient_clinic_paid_status + the financial sync claim, reduced.
      if (
        !sync ||
        !contract ||
        contract.financialStatus !== "PAGANTE" ||
        args.financial_provisioning_id !== sync.syncId ||
        args.empresa_id !== SCOPE.empresaId ||
        args.product_id !== SCOPE.productId ||
        args.beneficiary_client_id !== clientId
      )
        throw Object.assign(new Error("clinic_paid_forbidden"), { status: 403 });
      // Real EVA LSX financial sync (create or adopt + plan + tag + status).
      await syncClinicFinancialPlan(
        lsx.fetcher as typeof fetch,
        LSX_CONFIG,
        {
          clientId,
          cpf: state.identity!.cpf,
          name: state.identity!.fullName,
          phone: state.identity!.phone,
          financialStatus: "PAGANTE",
          providerPlanId: LSX_PLAN_ID[journey.planCode] as 203 | 204 | 206,
          coverageUntil: contract.coverageUntil!,
          version: sync.version,
          allowCreate: true,
          provisioningId: sync.syncId,
        },
        "provision",
      );
      // Real EVA LSX emergency client, with the provider session URL guard.
      const created = await withLsxFetch(lsx, () =>
        createEmergencyConsultation(
          { cpf: state.identity!.cpf, external_url: `${PATIENT_ORIGIN}/cliente/saude` },
          LSX_CONFIG,
        ),
      );
      emit("consultation.used", {
        session_id: created.consultation_code,
        access_kind: "PAID",
        source: "eva-clinic-emergency-session",
      });
      return {
        ok: true,
        status: "ACTIVE",
        attemptId: randomUUID(),
        consultationCode: created.consultation_code,
        sessionUrl: created.magic_link,
        created: created.created,
        reused: false,
        externalEffects: true,
      };
    }
    // Scheduling catalogue, read once the clinical link exists; not part of the sale.
    if (name === "eva-clinic-catalog") return { ok: true, result: [] };
    calls.unexpected.push(`function ${name}`);
    throw Object.assign(new Error("operation_denied"), { status: 403 });
  };

  const auth = async (path: string, body: Record<string, unknown>): Promise<unknown> => {
    switch (path) {
      case "/first-access/redeem": {
        const [challengeId] = String(body.challenge).split(".");
        const expected = await signPatientFirstAccessChallenge(challengeId, FIRST_ACCESS_SECRET);
        if (challengeId !== lead.challengeId || body.challenge !== expected)
          throw Object.assign(new Error("authentication_required"), { status: 401 });
        state.redeemedCpf = String(body.cpf);
        state.limited = { pinConfigured: false, unlocked: false };
        return limitedBody();
      }
      case "/first-access/pin": {
        expect(body).toMatchObject({ pin: HOLDER.limitedPin, confirmation: HOLDER.limitedPin });
        expect(body.consentAccepted).toBe(true);
        state.limited = {
          pinConfigured: true,
          unlocked: true,
          firstName: String(body.fullName).split(" ")[0],
        };
        return limitedBody();
      }
      case "/registration/start": {
        calls.registrationStart.push(body);
        state.registrationChallenge = `${randomUUID()}.synthetic-registration`;
        return { challenge: state.registrationChallenge };
      }
      case "/registration/complete": {
        calls.registrationComplete.push(body);
        if (body.challenge !== state.registrationChallenge || body.otp !== "123456")
          throw Object.assign(new Error("authentication_required"), { status: 401 });
        state.identity = {
          fullName: String(body.fullName),
          cpf: String(body.cpf),
          phone: String(body.phone),
        };
        state.session = "registered";
        return { ...sessionBody(), completed: true };
      }
      case "/pin": {
        expect(body).toEqual({ pin: HOLDER.pin, confirmation: HOLDER.pin });
        if (state.session === "anonymous")
          throw Object.assign(new Error("authentication_required"), { status: 401 });
        state.session = "pin";
        return sessionBody();
      }
      case "/proxy": {
        if (state.session !== "pin")
          throw Object.assign(new Error("authentication_required"), { status: 401 });
        const kind = String(body.kind);
        const name = String(body.name);
        const args = (body.args ?? {}) as Record<string, unknown>;
        return { data: kind === "rpc" ? rpc(name, args) : await fn(name, args) };
      }
      default:
        calls.unexpected.push(`auth ${path}`);
        throw Object.assign(new Error("not_found"), { status: 404 });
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
    if (url.origin === LSX_ORIGIN && request.method() === "GET")
      // The provider's video room, as a static stand-in (its favicon gets a 404).
      return request.isNavigationRequest()
        ? route.fulfill({
            status: 200,
            contentType: "text/html; charset=utf-8",
            body: "<!doctype html><title>Sala de atendimento sintética</title><h1>Sala de atendimento LSX sintética</h1>",
          })
        : route.fulfill({ status: 404, body: "" });
    if (url.origin !== PATIENT_ORIGIN) {
      calls.unexpected.push(`${request.method()} ${url.origin}${url.pathname}`);
      return route.abort();
    }
    if (url.pathname === "/api/patient-auth/session" && request.method() === "GET")
      return json(sessionBody());
    if (url.pathname === "/api/patient-auth/first-access/session" && request.method() === "GET")
      return json(state.limited ? limitedBody() : { state: "unavailable" });
    if (url.pathname.startsWith("/api/patient-auth/") && request.method() === "POST") {
      try {
        return await json(
          await auth(
            url.pathname.slice("/api/patient-auth".length),
            (request.postDataJSON() ?? {}) as Record<string, unknown>,
          ),
        );
      } catch (error) {
        const failure = error as Error & { status?: number };
        if (!failure.status) calls.unexpected.push(`error ${failure.message}`);
        return json({ error: failure.message }, failure.status ?? 500);
      }
    }
    if (request.method() === "GET" && !url.pathname.startsWith("/api/")) {
      // The document and static files of the real bundle, from this run's server.
      const response = await route.fetch({
        url: new URL(url.pathname + url.search, loopback).href,
        maxRedirects: 0,
      });
      return route.fulfill({ response });
    }
    calls.unexpected.push(`${request.method()} ${url.pathname}`);
    return route.abort();
  });
  page.on("pageerror", (error) => console.error("synthetic-sale-page-error", error.message));

  /** The real EVA Asaas webhook handler, with the account resolved from a synthetic token. */
  const asaasWebhook = createAsaasWebhookHandler({
    authenticate: async (request) =>
      request.headers.get("asaas-access-token") === ASAAS_WEBHOOK_TOKEN ? ASAAS_CONTEXT : null,
    service: {
      rpc: async (name, parameters) => {
        expect(name).toBe("eva_finance_asaas_event_receive");
        expect(parameters).toMatchObject({
          p_empresa_id: ASAAS_CONTEXT.empresaId,
          p_account_ref: ASAAS_CONTEXT.accountRef,
        });
        const event = parameters.p_event as Record<string, unknown>;
        const duplicate = state.asaasEvents.has(String(event.eventId));
        if (!duplicate) state.asaasEvents.set(String(event.eventId), event);
        return {
          data: {
            id: randomUUID(),
            status: duplicate ? "PROCESSED" : "PENDING_PROCESSING",
            duplicate,
            externalEffects: false,
          },
          error: null,
        };
      },
    },
  });
  /** The inbox worker, reduced: a RECEIVED event for the plan's charge pays the contract. */
  const processAsaasInbox = () => {
    for (const event of state.asaasEvents.values()) {
      const contract = state.contract;
      if (
        contract &&
        event.category === "RECEIVED" &&
        event.paymentId === contract.paymentId &&
        event.externalReference === contract.contractId &&
        event.grossAmountCents === plan.amountCents &&
        contract.financialStatus !== "PAGANTE"
      ) {
        contract.financialStatus = "PAGANTE";
        contract.coverageUntil = futureCoverage(31);
        emit("payment.received", {
          contract_id: contract.contractId,
          payment_id: contract.paymentId,
          source: "webhook_asaas",
        });
      }
    }
  };

  return { lead, lsx, state, calls, clientId, asaasWebhook, processAsaasInbox, emit };
}

function asaasDelivery(token: string, payload: unknown) {
  return new Request("https://eva-synthetic.invalid/functions/v1/asaas-webhook", {
    method: "POST",
    headers: { "content-type": "application/json", "asaas-access-token": token },
    body: JSON.stringify(payload),
  });
}

test("the WhatsApp link text matches what process-message sends", () => {
  // Guard against drift: the journey rebuilds the WhatsApp message by hand.
  const source = readFileSync("supabase/functions/process-message/index.ts", "utf8");
  expect(source).toContain(
    "return `${configuredPatientOrigin()}/entrada-clinica?challenge=${encodeURIComponent(challenge)}`;",
  );
  expect(source).toContain(
    "Pelo link abaixo você faz seu cadastro e a primeira consulta grátis, e depois pode escolher seu plano:\\n${portalLink}\\n${PORTAL_LINK_FOOTER}",
  );
  expect(source).toContain(
    '"O link é pessoal e expira em 20 minutos. Não envie CPF, senha ou dados de pagamento pelo WhatsApp."',
  );
  expect(source).toContain("signPatientFirstAccessChallenge(challengeId, signingSecret)");
});

for (const journey of journeys) {
  test(`MobiMedical sale end to end: ${journey.name}`, async ({ page, baseURL }) => {
    test.setTimeout(120_000);
    if (journey.phone) await page.setViewportSize({ width: 375, height: 812 });
    const bff = await syntheticPatientBff(page, baseURL, journey);

    // 1. Lead on WhatsApp: the agent marker became a signed portal link.
    expect(bff.lead.message).not.toContain("OPEN_EVA_PATIENT_REGISTRATION");
    const link = bff.lead.message.match(/^(https:\/\/\S+\/entrada-clinica\?challenge=\S+)$/m)?.[1];
    expect(link).toBe(
      `${PATIENT_ORIGIN}/entrada-clinica?challenge=${encodeURIComponent(bff.lead.challenge)}`,
    );

    // 2. Portal link: CPF confirmation opens the limited first access.
    await page.goto(link!);
    await expect(page.getByRole("heading", { name: "Acesso inicial pelo WhatsApp" })).toBeVisible();
    await page.getByLabel("CPF", { exact: true }).fill(HOLDER.cpf);
    await page.getByRole("button", { name: "Continuar" }).click();
    await page.getByLabel("Nome completo").fill(HOLDER.fullName);
    await page.getByLabel("PIN de 4 números").fill(HOLDER.limitedPin);
    await page.getByLabel("Repita o PIN").fill(HOLDER.limitedPin);
    await page.getByLabel("Autorizo o cadastro inicial").check();
    await page.getByRole("button", { name: "Confirmar cadastro inicial" }).click();
    expect(bff.state.redeemedCpf).toBe(HOLDER.cpf);
    await expect(page).not.toHaveURL(/challenge=/);
    await page.getByRole("link", { name: "Criar minha conta e escolher o plano" }).click();

    // 3. Portal sign-up, prefilled from the first access, then the account PIN.
    await expect(page).toHaveURL(/\/login\?cadastro=1$/);
    await page.getByRole("button", { name: "Continuar" }).click();
    await expect(page.getByLabel("Nome completo", { exact: true })).toHaveValue(HOLDER.fullName);
    await page.getByRole("button", { name: "Continuar" }).click();
    await expect(page.getByLabel("CPF", { exact: true })).toHaveValue("529.982.247-25");
    await page.getByRole("button", { name: "Continuar" }).click();
    await page.getByLabel("Celular com DDD", { exact: true }).fill(HOLDER.phone);
    await page.getByRole("button", { name: "Continuar" }).click();
    await page.getByRole("checkbox").check();
    await page.getByRole("button", { name: "Receber código no WhatsApp" }).click();
    await page.getByPlaceholder("Digite o código").fill("123456");
    await page.getByRole("button", { name: "Criar meu acesso" }).click();
    expect(bff.calls.registrationStart[0]).toMatchObject({
      fullName: HOLDER.fullName,
      cpf: HOLDER.cpf,
      phone: HOLDER.phone,
      consentAccepted: true,
    });
    await page.getByLabel("PIN de 4 números").fill(HOLDER.pin);
    await page.getByLabel("Repita o PIN").fill(HOLDER.pin);
    await page.getByRole("button", { name: "Salvar PIN" }).click();
    // Política and Termos already accepted: the wizard goes straight to the end.
    await page.getByRole("button", { name: "Entrar no portal" }).click();
    await expect(page).toHaveURL(/\/cliente\/saude$/);
    await expect(page.getByRole("heading", { name: "Seu acesso está pronto" })).toBeVisible();
    await expect(page.getByTestId("patient-emergency-start")).toHaveCount(0);

    // 4. Plan choice in Financeiro.
    await page.getByRole("button", { name: "Financeiro", exact: true }).click();
    await expect(page.getByRole("heading", { name: "Escolha seu plano" })).toBeVisible();
    await page.getByRole("radio", { name: journey.radio }).check();
    const dependentLabels = [
      "CPF do dependente 1",
      "CPF do dependente 2",
      "CPF da pessoa adicional 1",
    ];
    const dependentPhoneLabels = [
      "Celular do dependente 1",
      "Celular do dependente 2",
      "Celular da pessoa adicional 1",
    ];
    if (journey.dependentCpfs.length > 0) {
      // Dependente exige CPF e celular: a mask shows, a CPF alone and a landline are refused
      // on screen, and nothing reaches the checkout.
      const firstCpf = page.getByLabel(dependentLabels[0], { exact: true });
      const firstPhone = page.getByLabel(dependentPhoneLabels[0], { exact: true });
      await firstCpf.fill(journey.dependentCpfs[0]);
      await expect(firstCpf).toHaveValue("111.444.777-35");
      await expect(firstPhone).toHaveAttribute("aria-required", "true");
      await page.getByRole("button", { name: "Continuar com este plano" }).click();
      await expect(page.getByRole("alert")).toContainText("Informe o celular do dependente");
      await firstPhone.fill("4132345678");
      await page.getByRole("button", { name: "Continuar com este plano" }).click();
      await expect(page.getByRole("alert")).toContainText("Celular do dependente inválido");
      expect(bff.calls.checkout).toHaveLength(0);
      if (journey.phone) {
        const overflow = await page.evaluate(
          () => document.documentElement.scrollWidth - document.documentElement.clientWidth,
        );
        expect(overflow).toBeLessThanOrEqual(0);
      }
    }
    for (const [index, cpf] of journey.dependentCpfs.entries()) {
      await page.getByLabel(dependentLabels[index], { exact: true }).fill(cpf);
      await page
        .getByLabel(dependentPhoneLabels[index], { exact: true })
        .fill(DEPENDENT_PHONES[index]);
    }
    await page.getByRole("button", { name: "Continuar com este plano" }).click();

    // 5. PIX from Asaas (synthetic), shown on the portal itself.
    const pix = page.getByRole("group", { name: "Pagamento com PIX" });
    await expect(pix).toBeVisible();
    await expect(pix.getByLabel("PIX copia e cola")).toHaveValue(bff.state.contract!.copyPaste);
    await expect(pix.getByRole("link", { name: "Abrir fatura" })).toHaveAttribute(
      "href",
      bff.state.contract!.paymentUrl,
    );
    expect(bff.calls.checkout).toHaveLength(1);
    expect(bff.calls.checkout[0]).toMatchObject({
      plan_code: journey.planCode,
      dependent_cpfs: journey.dependentCpfs,
      dependent_phones: DEPENDENT_PHONES.slice(0, journey.dependentCpfs.length),
    });

    // Without the webhook the plan stays pending: no pronto atendimento yet.
    await page.reload();
    await page.getByRole("button", { name: "Financeiro", exact: true }).click();
    await expect(page.getByRole("heading", { name: "Minha contratação" })).toBeVisible();
    await page.getByRole("button", { name: "Início", exact: true }).click();
    await expect(page.getByTestId("patient-emergency-start")).toHaveCount(0);

    // 6. Asaas payment webhook through the real EVA handler.
    const contract = bff.state.contract!;
    const payload = {
      id: `evt_${contract.paymentId}`,
      event: "PAYMENT_RECEIVED",
      payment: {
        id: contract.paymentId,
        status: "RECEIVED",
        value: (
          PLAN_CATALOG.find((item) => item.planCode === journey.planCode)!.amountCents / 100
        ).toFixed(2),
        externalReference: contract.contractId,
        paymentDate: new Date().toISOString().slice(0, 10),
      },
    };
    const forged = await bff.asaasWebhook(asaasDelivery("wrong-token", payload));
    expect(forged.status).toBe(401);
    expect(bff.state.asaasEvents.size).toBe(0);
    const delivered = await bff.asaasWebhook(asaasDelivery(ASAAS_WEBHOOK_TOKEN, payload));
    expect(delivered.status).toBe(200);
    expect(await delivered.json()).toMatchObject({
      status: "PENDING_PROCESSING",
      duplicate: false,
    });
    const redelivered = await bff.asaasWebhook(asaasDelivery(ASAAS_WEBHOOK_TOKEN, payload));
    expect(redelivered.status).toBe(200);
    expect(await redelivered.json()).toMatchObject({ status: "ALREADY_RECEIVED", duplicate: true });
    bff.processAsaasInbox();
    expect(contract.financialStatus).toBe("PAGANTE");

    // 7. Plan active.
    await page.reload();
    await page.getByRole("button", { name: "Financeiro", exact: true }).click();
    await expect(page.getByRole("heading", { name: "Plano ativo" })).toBeVisible();
    if (journey.dependentCpfs.length > 0)
      await expect(page.getByText(/2 vagas de dependente e 1 de pessoa adicional/)).toBeVisible();
    await page.getByRole("button", { name: "Início", exact: true }).click();
    await expect(page.getByText(/Seu plano está ativo/)).toBeVisible();

    // 8. Paid pronto atendimento: LSX sync and emergency room, 9. video link.
    const start = page.getByTestId("patient-emergency-start");
    await expect(start).toHaveText(/Iniciar pronto atendimento/);
    // Consent by action: the tap authorizes; the line under the button quotes it.
    await expect(start).toHaveAccessibleDescription(
      /Autorizo compartilhar minha identidade clínica para preparar meu pronto atendimento/,
    );
    await start.click();
    await page
      .waitForURL((url) => url.origin === LSX_ORIGIN, { timeout: 20_000 })
      .catch((error: unknown) => {
        // Name the failing step (e.g. clinic_provider_rejected from the LSX sync).
        throw new Error(
          `The LSX video link did not open. Synthetic BFF errors: ${bff.calls.unexpected.join(", ") || "none"}`,
          { cause: error },
        );
      });
    expect(bff.lsx.consultations).toHaveLength(1);
    expect(page.url()).toBe(bff.lsx.consultations[0].magicLink);
    await expect(
      page.getByRole("heading", { name: "Sala de atendimento LSX sintética" }),
    ).toBeVisible();

    expect(bff.calls.paidPrepare).toBe(1);
    expect(bff.calls.emergency).toHaveLength(1);
    expect(bff.calls.emergency[0]).toMatchObject({
      empresa_id: SCOPE.empresaId,
      product_id: SCOPE.productId,
      beneficiary_client_id: bff.clientId,
      financial_provisioning_id: bff.state.paidSync!.syncId,
    });
    const holderInLsx = bff.lsx.patients.filter((patient) => patient.cpf === HOLDER.cpf);
    expect(holderInLsx).toHaveLength(1);
    expect(holderInLsx[0]).toMatchObject({
      status: "ACTIVE",
      plan_id: LSX_PLAN_ID[journey.planCode],
      is_holder: true,
      extra_fields: {
        eva_client_id: bff.clientId,
        eva_financial_sync_id: bff.state.paidSync!.syncId,
      },
    });
    expect(holderInLsx[0].plan_expiry_date).toMatch(/^\d{4}-\d\d-\d\d$/);
    const creates = bff.lsx.calls.filter((call) => call.path === "/api/clinic/create-patient/");
    if (journey.lsxPreRegistered) {
      // Adopted, never duplicated: same LSX id, no create-patient.
      expect(holderInLsx[0].id).toBe(9001);
      expect(creates).toHaveLength(0);
    } else {
      expect(creates).toHaveLength(1);
      expect(creates[0].body).toMatchObject({
        cpf: HOLDER.cpf,
        plan_id: LSX_PLAN_ID[journey.planCode],
      });
    }

    expect(bff.calls.unexpected).toEqual([]);
    // Reads the portal tolerates as "not deployed" (the BFF answers 400); listed for review.
    if (bff.calls.unmockedRpc.length > 0)
      test.info().annotations.push({
        type: "unmocked-rpc",
        description: [...new Set(bff.calls.unmockedRpc)].join(", "),
      });
  });
}

// The integrated flow of docs/eden/specs/eva-modelo-integrado-20261026.md:
//
//   ad lead (Meta) -> Eva approaches on WhatsApp -> free visit (degustação) ->
//   portal -> trial consultation in LSX -> plan offer -> PIX -> PAGANTE -> LSX active.
//
// Capture and approach are not in main yet: the lead arrives as the contract's
// lead.created and the approach is the agent turn process-message runs today.
// Every canonical event is recorded in a synthetic eva_event_ledger, and the
// journey checks the order, the status transitions and that no payload carries
// personal data. Nothing reaches Meta, WhatsApp, Asaas or LSX.
const AD_LEAD_JOURNEY: Journey = {
  name: "ad lead with free visit first",
  planCode: "INDIVIDUAL",
  radio: /^Individual — R\$ 39,90\/mês/,
  dependentCpfs: [],
  lsxPreRegistered: false,
  trialFirst: true,
};

test("integrated flow: ad lead -> Eva -> free visit -> PIX -> PAGANTE -> LSX active", async ({
  page,
  baseURL,
}, testInfo) => {
  test.setTimeout(150_000);
  // Owner rule: phone (375px) and desktop (1440px), one per project.
  await page.setViewportSize(
    testInfo.project.name.startsWith("mobile")
      ? { width: 375, height: 812 }
      : { width: 1440, height: 900 },
  );
  const bff = await syntheticPatientBff(page, baseURL, AD_LEAD_JOURNEY);
  const consent = (text: RegExp) => page.getByRole("checkbox", { name: text });

  // 1. Ad lead: Meta lead form captured with channel, owner and UTM (contract section 4).
  bff.emit("lead.created", {
    channel: "ANUNCIO_META",
    owner: "EVA_INTERNO",
    utm: {
      source: "facebook",
      medium: "paid_social",
      campaign: "mobi-b2c-curitiba",
      content: "video-pa-24h",
      term: null,
    },
    campaign_id: "synthetic-meta-campaign",
    gera_comissao: false,
    actor: null,
    source: "meta_lead_ads",
  });
  expect(bff.state.status).toBeNull();

  // 2. Eva approaches on WhatsApp with the signed portal link (first visit is free).
  expect(bff.lead.message).toMatch(/primeira consulta grátis/);
  const link = bff.lead.message.match(/^(https:\/\/\S+\/entrada-clinica\?challenge=\S+)$/m)?.[1];
  expect(link).toBeTruthy();

  // 3. Portal: limited first access, account and PIN.
  await page.goto(link!);
  await page.getByLabel("CPF", { exact: true }).fill(HOLDER.cpf);
  await page.getByRole("button", { name: "Continuar" }).click();
  await page.getByLabel("Nome completo").fill(HOLDER.fullName);
  await page.getByLabel("PIN de 4 números").fill(HOLDER.limitedPin);
  await page.getByLabel("Repita o PIN").fill(HOLDER.limitedPin);
  await page.getByLabel("Autorizo o cadastro inicial").check();
  await page.getByRole("button", { name: "Confirmar cadastro inicial" }).click();
  await page.getByRole("link", { name: "Criar minha conta e escolher o plano" }).click();
  await expect(page).toHaveURL(/\/login\?cadastro=1$/);
  for (let step = 0; step < 3; step += 1)
    await page.getByRole("button", { name: "Continuar" }).click(); // tipo, nome e CPF já vêm
  await page.getByLabel("Celular com DDD", { exact: true }).fill(HOLDER.phone);
  await page.getByRole("button", { name: "Continuar" }).click();
  await page.getByRole("checkbox").check();
  await page.getByRole("button", { name: "Receber código no WhatsApp" }).click();
  await page.getByPlaceholder("Digite o código").fill("123456");
  await page.getByRole("button", { name: "Criar meu acesso" }).click();
  await page.getByLabel("PIN de 4 números").fill(HOLDER.pin);
  await page.getByLabel("Repita o PIN").fill(HOLDER.pin);
  await page.getByRole("button", { name: "Salvar PIN" }).click();
  // Política and Termos already accepted: the wizard goes straight to the end.
  await page.getByRole("button", { name: "Entrar no portal" }).click();
  await expect(page).toHaveURL(/\/cliente\/saude$/);

  // 4. Degustação: the free visit is offered before any plan.
  await expect(page.getByText("Sua primeira consulta gratuita está disponível.")).toBeVisible();
  const freeVisit = page.getByTestId("patient-emergency-start").first();
  await expect(freeVisit).toHaveText(/Fazer primeira consulta gratuita/);
  // Starting the visit is the consent: the button is enabled and the line under
  // it, tied by aria-describedby, quotes the same consent text the server records.
  await expect(freeVisit).toBeEnabled();
  await expect(freeVisit).toHaveAccessibleDescription(
    /Ao iniciar, você autoriza:.*preparar esta consulta gratuita/,
  );
  await freeVisit.click();

  // 5. Trial consultation: LSX patient on plan 207 with the Degustação tag.
  await page.waitForURL((url) => url.origin === LSX_ORIGIN, { timeout: 20_000 });
  expect(bff.calls.trialPrepare).toBe(1);
  expect(bff.lsx.consultations).toHaveLength(1);
  const trialTag = bff.lsx.tags.find((tag) => tag.name === "Degustação");
  expect(trialTag).toBeTruthy();
  const afterTrial = bff.lsx.patients.filter((patient) => patient.cpf === HOLDER.cpf);
  expect(afterTrial).toHaveLength(1);
  expect(afterTrial[0]).toMatchObject({ plan_id: 207, status: "ACTIVE" });
  expect(afterTrial[0].tags).toContain(trialTag!.id);
  expect(bff.state.trial?.used).toBe(true);
  // Owner decision (26/10): an unpaid free visit ends as OPORTUNIDADE, still offered the plan.
  // The LSX deactivation is the "status na LSX" front, not covered here yet.
  expect(bff.state.status).toBe("OPORTUNIDADE");
  expect(LSX_ACTIVE.OPORTUNIDADE).toBe(false);

  // 6. Offer: back in the portal the free visit is gone and the plans are offered.
  await page.goto(`${PATIENT_ORIGIN}/cliente/saude`);
  await expect(page.getByText(/Fazer primeira consulta gratuita/)).toHaveCount(0);
  await page.getByRole("button", { name: "Financeiro", exact: true }).click();
  await expect(page.getByRole("heading", { name: "Escolha seu plano" })).toBeVisible();
  await page.getByRole("radio", { name: AD_LEAD_JOURNEY.radio }).check();
  await page.getByRole("button", { name: "Continuar com este plano" }).click();

  // 7. PIX (synthetic Asaas) and the payment webhook through the real handler.
  const pix = page.getByRole("group", { name: "Pagamento com PIX" });
  await expect(pix.getByLabel("PIX copia e cola")).toHaveValue(bff.state.contract!.copyPaste);
  const contract = bff.state.contract!;
  const delivered = await bff.asaasWebhook(
    asaasDelivery(ASAAS_WEBHOOK_TOKEN, {
      id: `evt_${contract.paymentId}`,
      event: "PAYMENT_RECEIVED",
      payment: {
        id: contract.paymentId,
        status: "RECEIVED",
        value: "39.90",
        externalReference: contract.contractId,
        paymentDate: new Date().toISOString().slice(0, 10),
      },
    }),
  );
  expect(delivered.status).toBe(200);
  bff.processAsaasInbox();

  // 8. PAGANTE: plan active in the portal.
  expect(bff.state.status).toBe("PAGANTE");
  await page.reload();
  await page.getByRole("button", { name: "Financeiro", exact: true }).click();
  await expect(page.getByRole("heading", { name: "Plano ativo" })).toBeVisible();
  await page.getByRole("button", { name: "Início", exact: true }).click();

  // 9. LSX active: the paid pronto atendimento moves the same LSX patient to plan 203.
  const start = page.getByTestId("patient-emergency-start").first();
  await expect(start).toHaveText(/Iniciar pronto atendimento/);
  const paidConsent = consent(/preparar meu pronto atendimento/).first();
  if (await paidConsent.isVisible()) await paidConsent.check();
  await start.click();
  await page.waitForURL((url) => url.origin === LSX_ORIGIN, { timeout: 20_000 });
  expect(bff.lsx.consultations).toHaveLength(2);
  const holderInLsx = bff.lsx.patients.filter((patient) => patient.cpf === HOLDER.cpf);
  expect(holderInLsx).toHaveLength(1);
  expect(holderInLsx[0].id).toBe(afterTrial[0].id);
  expect(holderInLsx[0]).toMatchObject({
    status: "ACTIVE",
    plan_id: LSX_PLAN_ID.INDIVIDUAL,
    extra_fields: { eva_client_id: bff.clientId },
  });
  expect(holderInLsx[0].tags).not.toContain(trialTag!.id);
  expect(LSX_ACTIVE[bff.state.status!]).toBe(true);
  expect(bff.lsx.calls.filter((call) => call.path === "/api/clinic/create-patient/")).toHaveLength(
    1,
  );

  // Canonical events, in order, with status.changed caused by the right event.
  const ledger = bff.state.ledger;
  expect(ledger.map((row) => row.event_type)).toEqual([
    "lead.created",
    "trial.started",
    "status.changed",
    "consultation.used",
    "trial.ended",
    "status.changed",
    "payment.received",
    "status.changed",
    "consultation.used",
  ]);
  const changes = ledger.filter((row) => row.event_type === "status.changed");
  expect(changes.map((row) => [row.payload.status_before, row.payload.status_after])).toEqual([
    [null, "DEGUSTACAO"],
    ["DEGUSTACAO", "OPORTUNIDADE"],
    ["OPORTUNIDADE", "PAGANTE"],
  ]);
  expect(
    changes.map((change) => ledger.find((row) => row.id === change.causation_id)?.event_type),
  ).toEqual(["trial.started", "trial.ended", "payment.received"]);
  expect(ledger.find((row) => row.event_type === "consultation.used")?.payload.access_kind).toBe(
    "TRIAL",
  );
  for (const row of ledger) {
    expect(row).toMatchObject({ aggregate_type: "client", aggregate_id: bff.clientId });
    expect(row.payload.empresa_id).toBe(SCOPE.empresaId);
    // No personal data in event payloads (contract section 3).
    const text = JSON.stringify(row.payload);
    for (const personal of [HOLDER.cpf, HOLDER.phone, HOLDER.fullName, "Maria"])
      expect(text).not.toContain(personal);
  }

  expect(bff.calls.unexpected).toEqual([]);
});
