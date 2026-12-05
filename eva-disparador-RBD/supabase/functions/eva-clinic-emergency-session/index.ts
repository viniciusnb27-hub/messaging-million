import * as mobmedical from "../_shared/mobmedical.ts";
import { approvedClinicReturnUrl } from "../_shared/clinic-readiness.ts";
import { provisionClinicalTrial } from "../_shared/clinic-trial-provisioning.ts";
import {
  CLINIC_PROVIDER_REJECTED,
  syncClinicFinancialPlan,
} from "../_shared/clinic-financial-plan-sync.ts";
import { recheckEmergencySessionBeforeReuse } from "../_shared/clinic-emergency-session-recheck.ts";
import {
  cancelOpenEmergencySession,
  emergencyCancelAvailability,
  EmergencyCancelRetryableError,
} from "../_shared/clinic-emergency-session-cancel.ts";
import { failureLogger, failureReason, prefixedReason } from "../_shared/failure-log.ts";
import {
  createServiceClient,
  createUserClient,
  errorResponse,
  handlePreflight,
  HttpError,
  jsonResponse,
  readValidatedJson,
  requirePost,
  requireUser,
  z,
} from "../_shared/request-security.ts";

const requestSchema = z
  .object({
    empresa_id: z.string().uuid(),
    product_id: z.string().uuid(),
    beneficiary_client_id: z.string().uuid(),
    idempotency_key: z.string().uuid(),
    trial_provisioning_id: z.string().uuid().optional(),
    reconcile_trial: z.boolean().optional(),
    financial_provisioning_id: z.string().uuid().optional(),
    reconcile_financial: z.boolean().optional(),
  })
  .strict()
  .refine((input) => !input.reconcile_trial || Boolean(input.trial_provisioning_id))
  .refine((input) => !input.reconcile_financial || Boolean(input.financial_provisioning_id))
  .refine((input) => !(input.trial_provisioning_id && input.financial_provisioning_id));

// The patient ends their own open PA (provider cancel-emergency-consultation),
// or asks whether that is offered now ("cancel_status", read-only). Only the
// scope crosses: the consultation code is read from EVA's open session.
const cancelSchema = z
  .object({
    action: z.enum(["cancel", "cancel_status"]),
    empresa_id: z.string().uuid(),
    product_id: z.string().uuid(),
    beneficiary_client_id: z.string().uuid(),
  })
  .strict();
type CancelInput = z.infer<typeof cancelSchema>;

// Staff ends a patient's open PA from the CRM ("staff_cancel", with the reason it
// typed), or asks whether that is offered now ("staff_cancel_status", read-only).
// Only the company, the client and the reason cross: the product, the open session
// and its consultation code are resolved server-side (20261031232910).
const staffCancelSchema = z
  .object({
    action: z.literal("staff_cancel"),
    empresa_id: z.string().uuid(),
    beneficiary_client_id: z.string().uuid(),
    reason: z.string().trim().min(10).max(300),
  })
  .strict();
const staffStatusSchema = z
  .object({
    action: z.literal("staff_cancel_status"),
    empresa_id: z.string().uuid(),
    beneficiary_client_id: z.string().uuid(),
  })
  .strict();
type StaffInput = z.infer<typeof staffCancelSchema> | z.infer<typeof staffStatusSchema>;
const bodySchema = z.union([cancelSchema, staffCancelSchema, staffStatusSchema, requestSchema]);

function isCancelInput(input: z.infer<typeof bodySchema>): input is CancelInput {
  return "action" in input && (input.action === "cancel" || input.action === "cancel_status");
}

function isStaffInput(input: z.infer<typeof bodySchema>): input is StaffInput {
  return (
    "action" in input && (input.action === "staff_cancel" || input.action === "staff_cancel_status")
  );
}

type Scope = { empresaId: string; productId: string; beneficiaryClientId: string };
type Provider = {
  enabled?: boolean;
  configured?: boolean;
  effectMode?: string;
  defaultAgentId?: string | null;
};
type ReadyProvider = Provider & {
  enabled: true;
  configured: true;
  effectMode: "ACTIVE";
  defaultAgentId: string;
};
type Authorized = { scope?: Scope; provider?: Provider; externalEffects?: false };
type Claim = {
  outcome?: string;
  attemptId?: string | null;
  patientCpf?: string | null;
  consultationCode?: string | null;
  sessionUrl?: string | null;
  reused?: boolean;
  reason?: string;
};
type Completed = {
  status?: string;
  attemptId?: string | null;
  consultationCode?: string | null;
  sessionUrl?: string | null;
};
type Trial = {
  trialId?: string;
  status?: string;
  empresaId?: string;
  productId?: string;
  clientId?: string;
  providerPlanId?: number;
  providerBaseUrl?: string;
  defaultAgentId?: string;
  cpf?: string;
  name?: string;
  email?: string;
  phone?: string;
};

function sameTrial(input: z.infer<typeof requestSchema>, trial: Trial | null): trial is Trial {
  return Boolean(
    trial &&
    trial.trialId === input.trial_provisioning_id &&
    trial.empresaId === input.empresa_id &&
    trial.productId === input.product_id &&
    trial.clientId === input.beneficiary_client_id &&
    trial.providerPlanId === 207,
  );
}

const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;
const CPF_RE = /^[0-9]{11}$/;
const CONSULTATION_CODE_RE = /^[^\s\p{Cc}]{1,180}$/u;

function isUuid(value: unknown): value is string {
  return typeof value === "string" && UUID_RE.test(value);
}

function isPatientCpf(value: unknown): value is string {
  return typeof value === "string" && CPF_RE.test(value);
}

function isConsultationCode(value: unknown): value is string {
  return typeof value === "string" && CONSULTATION_CODE_RE.test(value);
}

function sameScope(
  input: { empresa_id: string; product_id: string; beneficiary_client_id: string },
  scope: Scope | undefined,
) {
  return Boolean(
    scope &&
    scope.empresaId === input.empresa_id &&
    scope.productId === input.product_id &&
    scope.beneficiaryClientId === input.beneficiary_client_id,
  );
}

function configuredReturnUrl(): string {
  // The patient portal and EVA staff CRM are separate origins. Fail closed
  // instead of silently sending patients to the staff login.
  const result = approvedClinicReturnUrl(
    Deno.env.get("EVA_CLINIC_EMERGENCY_RETURN_URL"),
    Deno.env.get("EVA_CLINIC_PATIENT_ORIGIN")?.trim(),
    true,
  );
  if (!result)
    throw new HttpError(409, "clinic_return_not_ready", "Retorno clínico ainda não está pronto.");
  return result;
}

function providerSessionUrl(value: string, baseUrl: string): string {
  const sessionUrl = mobmedical.assertApprovedProviderSessionUrl(value);
  let expected: URL;
  try {
    expected = new URL(baseUrl);
  } catch {
    throw new HttpError(409, "clinic_provider_not_ready", "ClinicProvider ainda não está pronto.");
  }
  if (new URL(sessionUrl).origin !== expected.origin) {
    throw new HttpError(502, "clinic_provider_session_invalid", "Sessão clínica inválida.");
  }
  return sessionUrl;
}

// Every failure branch below logs event + reason (never CPF, name, phone or link).
const fail = failureLogger("eva-clinic-emergency-session");

// The clinic provider is enabled, configured and ACTIVE for the scope, and the real
// clinical effect gate is on. Shared by the patient and the staff paths.
function assertProviderReady(provider: Provider | undefined): asserts provider is ReadyProvider {
  if (
    !provider?.enabled ||
    !provider.configured ||
    provider.effectMode !== "ACTIVE" ||
    !provider.defaultAgentId
  ) {
    fail(
      "clinic_emergency_refused",
      !provider?.enabled
        ? "provider_disabled"
        : !provider.configured
          ? "provider_unconfigured"
          : provider.effectMode !== "ACTIVE"
            ? `provider_effect_${failureReason(provider.effectMode, "missing")}`
            : "provider_default_agent_missing",
      { status: 409 },
    );
    throw new HttpError(409, "clinic_provider_not_ready", "ClinicProvider ainda não está pronto.");
  }
  if (Deno.env.get("EVA_CLINIC_REAL_EFFECTS")?.trim() !== "1") {
    throw new HttpError(409, "clinic_real_effect_gate_off", "O gate clínico real está desligado.");
  }
}

// The provider base URL of the scope's ACTIVE clinic config, with its default agent
// in the same company, and the provider client config. Shared by both paths.
async function loadProviderConfig(
  service: ReturnType<typeof createServiceClient>,
  empresaId: string,
  productId: string,
  defaultAgentId: string,
) {
  const [{ data: agent, error: agentError }, { data: providerConfig, error: providerConfigError }] =
    await Promise.all([
      service
        .from("agents")
        .select("id")
        .eq("id", defaultAgentId)
        .eq("empresa_id", empresaId)
        .maybeSingle(),
      service
        .from("eva_clinic_product_config")
        .select("base_url, default_agent_id")
        .eq("empresa_id", empresaId)
        .eq("product_id", productId)
        .eq("provider_key", "MOBIMEDICAL")
        .eq("enabled", true)
        .eq("effect_mode", "ACTIVE")
        .maybeSingle(),
    ]);
  const providerBaseUrl = providerConfig?.base_url;
  if (
    agentError ||
    !agent?.id ||
    providerConfigError ||
    typeof providerBaseUrl !== "string" ||
    providerConfig?.default_agent_id !== defaultAgentId
  ) {
    fail(
      "clinic_emergency_refused",
      agentError
        ? prefixedReason("agent_error", agentError)
        : !agent?.id
          ? "agent_missing"
          : providerConfigError
            ? prefixedReason("provider_config_error", providerConfigError)
            : typeof providerBaseUrl !== "string"
              ? "provider_config_missing"
              : "provider_agent_mismatch",
      { status: 409 },
    );
    throw new HttpError(409, "clinic_provider_not_ready", "ClinicProvider ainda não está pronto.");
  }
  return { providerBaseUrl, cfg: mobmedical.getMedicalConfigFromEnv(providerBaseUrl) };
}

// Desfecho do reaproveitamento da sessão de vídeo. Sem CPF, código da consulta
// nem link: só o desfecho e o resultado da conferência na LSX.
function logReuse(
  event: string,
  outcome: string,
  message: string,
  recheck: { outcome: string; reason?: string },
) {
  try {
    console.info(
      JSON.stringify({
        level: "info",
        event,
        function: "eva-clinic-emergency-session",
        reason_code: outcome,
        message,
        recheck_outcome: recheck.outcome,
        recheck_reason: recheck.reason ?? null,
      }),
    );
  } catch {
    /* o log nunca muda a resposta */
  }
}

function unknownResponse(request: Request) {
  return jsonResponse(request, 202, {
    ok: false,
    status: "UNKNOWN",
    reason: "provider_outcome_unknown",
    blindRetryAllowed: false,
    externalEffects: true,
  });
}

function pendingResponse(request: Request, outcome: "IN_PROGRESS" | "UNKNOWN") {
  return jsonResponse(request, 202, {
    ok: false,
    status: outcome,
    reason: "clinic_reconciliation_pending",
    blindRetryAllowed: false,
    externalEffects: false,
    ...(outcome === "UNKNOWN" ? { externalOutcomeUnknown: true } : {}),
  });
}

const CANCEL_LOG_MESSAGE = {
  CANCELED:
    "O paciente encerrou o pronto atendimento que ainda estava na fila; a sessão foi fechada pelo recibo terminal.",
  ALREADY_ENDED: "O paciente pediu para encerrar, mas a consulta já estava encerrada.",
  IN_CARE:
    "O paciente pediu para encerrar, mas um profissional já está atendendo; nada mudou na Eva.",
  NOT_OPEN: "O paciente pediu para encerrar, mas não havia pronto atendimento aberto na Eva.",
  UNAVAILABLE:
    "O paciente pediu para encerrar, mas o encerramento pelo portal está desligado ou não vale para esta consulta; a clínica não foi chamada.",
  NOT_CONFIRMED:
    "Não consegui confirmar o encerramento na clínica parceira; a sessão ficou como estava.",
} as const;

const STAFF_CANCEL_LOG_MESSAGE = {
  CANCELED:
    "A equipe encerrou pelo CRM o pronto atendimento que ainda estava na fila; a sessão foi fechada pelo recibo terminal.",
  ALREADY_ENDED: "A equipe pediu pelo CRM para encerrar, mas a consulta já estava encerrada.",
  IN_CARE:
    "A equipe pediu pelo CRM para encerrar, mas um profissional já está atendendo; nada mudou na Eva.",
  NOT_OPEN:
    "A equipe pediu pelo CRM para encerrar, mas não havia pronto atendimento aberto na Eva.",
  UNAVAILABLE:
    "A equipe pediu pelo CRM para encerrar, mas o encerramento pela equipe está desligado ou não vale para esta consulta; a clínica não foi chamada.",
  NOT_CONFIRMED:
    "Não consegui confirmar na clínica parceira o encerramento pedido pela equipe; a sessão ficou como estava.",
} as const;

type CancelResponseInput = {
  service: ReturnType<typeof createServiceClient>;
  config: { base: string; token: string };
  actorUserId: string;
  empresaId: string;
  productId: string;
  beneficiaryClientId: string;
  /** Staff in the CRM (20261031232910); absent for the patient's own action. */
  staffReason?: string;
};

// The patient's "Encerrar consulta", or staff's "Encerrar pronto atendimento" in
// the CRM. Definite answers are 200 with an outcome (ok=false when nothing was
// closed); only a retryable failure is a 503, and then nothing was changed in EVA.
// Logs carry codes only, never the consultation code, CPF, link or the reason text.
async function cancelResponse(request: Request, input: CancelResponseInput) {
  const staff = input.staffReason !== undefined;
  const messages = staff ? STAFF_CANCEL_LOG_MESSAGE : CANCEL_LOG_MESSAGE;
  const scope = {
    actorUserId: input.actorUserId,
    empresaId: input.empresaId,
    productId: input.productId,
    beneficiaryClientId: input.beneficiaryClientId,
  };
  try {
    const result = await cancelOpenEmergencySession(
      {
        service: input.service,
        config: input.config,
        cancel: mobmedical.cancelEmergencyConsultation,
      },
      input.staffReason !== undefined
        ? { ...scope, actor: "STAFF", reason: input.staffReason }
        : scope,
    );
    const closed = result.outcome === "CANCELED" || result.outcome === "ALREADY_ENDED";
    if (closed || result.outcome === "IN_CARE") {
      try {
        console.info(
          JSON.stringify({
            level: "info",
            event: staff
              ? "clinic_emergency_session_staff_cancel"
              : "clinic_emergency_session_cancel",
            function: "eva-clinic-emergency-session",
            outcome: result.outcome,
            reason_code: result.reason,
            message: messages[result.outcome],
            usage_restored: result.usageRestored,
          }),
        );
      } catch {
        /* o log nunca muda a resposta */
      }
    } else
      fail(
        staff ? "clinic_emergency_staff_cancel_not_closed" : "clinic_emergency_cancel_not_closed",
        result.reason,
        {
          status: 200,
          message: messages[result.outcome],
          context: { outcome: result.outcome, provider_invoked: result.providerInvoked },
        },
      );
    return jsonResponse(request, 200, {
      ok: closed,
      outcome: result.outcome,
      ...(result.outcome === "CANCELED" ? { newVisitAvailable: result.newVisitAvailable } : {}),
      externalEffects: result.providerInvoked,
    });
  } catch (error) {
    const retryable = error instanceof EmergencyCancelRetryableError;
    fail(
      staff ? "clinic_emergency_staff_cancel_failed" : "clinic_emergency_cancel_failed",
      retryable ? error.reason : failureReason(error, "cancel_failed"),
      {
        status: 503,
        message: staff
          ? "Não consegui encerrar agora o pronto atendimento pedido pela equipe; nada foi alterado na Eva e a equipe pode tentar de novo."
          : "Não consegui encerrar o pronto atendimento agora; nada foi alterado na Eva e o paciente pode tentar de novo.",
        context: { provider_invoked: retryable ? error.providerInvoked : null },
      },
    );
    throw new HttpError(
      503,
      "clinic_emergency_cancel_unavailable",
      "Não foi possível encerrar agora. Tente de novo.",
    );
  }
}

// Read-only: may the portal (or, for staff, the CRM) offer ending the visit now?
// Never calls the provider; any failure answers available=false, so the button
// simply stays hidden.
async function cancelStatusResponse(
  request: Request,
  input: Omit<CancelResponseInput, "staffReason"> & { staff?: boolean },
) {
  let available = false;
  try {
    const status = await emergencyCancelAvailability(
      { service: input.service, config: input.config },
      {
        actorUserId: input.actorUserId,
        empresaId: input.empresaId,
        productId: input.productId,
        beneficiaryClientId: input.beneficiaryClientId,
        ...(input.staff ? { actor: "STAFF" as const } : {}),
      },
    );
    available = status.available;
  } catch (error) {
    fail(
      input.staff
        ? "clinic_emergency_staff_cancel_status_failed"
        : "clinic_emergency_cancel_status_failed",
      error instanceof EmergencyCancelRetryableError
        ? error.reason
        : failureReason(error, "status_failed"),
      {
        status: 200,
        message: input.staff
          ? "Não consegui conferir se a equipe pode encerrar o pronto atendimento deste paciente."
          : "Não consegui conferir se o paciente pode encerrar a consulta.",
      },
    );
  }
  return jsonResponse(request, 200, { ok: true, available, externalEffects: false });
}

// Staff ("staff_cancel" / "staff_cancel_status"): a separate path that never goes
// through the patient's authorize. The staff authority (clinic.pa.cancel in this
// company, never in a patient session of a staff alias) is checked under the
// caller's own JWT, which also resolves the MobiMedical product of the company;
// the service_role RPCs check it again. Same provider gate and config as the start.
async function staffResponse(request: Request, input: StaffInput, actorUserId: string) {
  const userClient = createUserClient(request);
  const service = createServiceClient();
  const { data, error } = await userClient.rpc("eva_clinic_emergency_staff_cancel_authorize", {
    p_empresa_id: input.empresa_id,
    p_beneficiary_client_id: input.beneficiary_client_id,
  });
  const authorized = data as Authorized | null;
  const scope = authorized?.scope;
  if (
    error ||
    !scope ||
    scope.empresaId !== input.empresa_id ||
    scope.beneficiaryClientId !== input.beneficiary_client_id ||
    !isUuid(scope.productId)
  ) {
    fail(
      "clinic_emergency_staff_refused",
      error ? prefixedReason("staff_authorize_error", error) : "staff_scope_mismatch",
      {
        status: 403,
        message:
          "Recusei o pedido da equipe para encerrar o pronto atendimento: quem pediu não tem a permissão clinic.pa.cancel nesta empresa, o paciente não é desta empresa ou a sessão é de paciente.",
      },
    );
    throw new HttpError(403, "clinic_emergency_forbidden", "Sessão clínica não autorizada.");
  }
  const provider = authorized?.provider;
  assertProviderReady(provider);
  const { cfg } = await loadProviderConfig(
    service,
    scope.empresaId,
    scope.productId,
    provider.defaultAgentId,
  );
  const common = {
    service,
    config: cfg,
    actorUserId,
    empresaId: scope.empresaId,
    productId: scope.productId,
    beneficiaryClientId: scope.beneficiaryClientId,
  };
  return input.action === "staff_cancel_status"
    ? await cancelStatusResponse(request, { ...common, staff: true })
    : await cancelResponse(request, { ...common, staffReason: input.reason });
}

Deno.serve(async (request) => {
  const preflight = handlePreflight(request);
  if (preflight) return preflight;
  try {
    requirePost(request);
    const user = await requireUser(request);
    const input = await readValidatedJson(request, bodySchema);
    if (isStaffInput(input)) return await staffResponse(request, input, user.id);
    const userClient = createUserClient(request);
    const service = createServiceClient();

    const { data: authorizedData, error: authorizedError } = await userClient.rpc(
      "eva_clinic_emergency_session_authorize",
      {
        p_empresa_id: input.empresa_id,
        p_product_id: input.product_id,
        p_beneficiary_client_id: input.beneficiary_client_id,
      },
    );
    if (authorizedError || !sameScope(input, (authorizedData as Authorized | null)?.scope)) {
      fail(
        "clinic_emergency_refused",
        authorizedError ? prefixedReason("authorize_error", authorizedError) : "scope_mismatch",
        { status: 403 },
      );
      throw new HttpError(403, "clinic_emergency_forbidden", "Sessão clínica não autorizada.");
    }
    const authorized = authorizedData as Authorized;
    const provider = authorized.provider;
    assertProviderReady(provider);
    // Ending a queue entry never sends the patient anywhere: no return URL needed.
    const externalUrl = isCancelInput(input) ? "" : configuredReturnUrl();

    const { providerBaseUrl, cfg } = await loadProviderConfig(
      service,
      input.empresa_id,
      input.product_id,
      provider.defaultAgentId,
    );

    if (isCancelInput(input)) {
      const cancelInput = {
        service,
        config: cfg,
        actorUserId: user.id,
        empresaId: input.empresa_id,
        productId: input.product_id,
        beneficiaryClientId: input.beneficiary_client_id,
      };
      return await (input.action === "cancel_status"
        ? cancelStatusResponse(request, cancelInput)
        : cancelResponse(request, cancelInput));
    }

    if (input.financial_provisioning_id) {
      type Paid = {
        syncId?: string;
        status?: string;
        empresaId?: string;
        productId?: string;
        clientId?: string;
        financialVersion?: string;
        financialStatus?: string;
        providerPlanId?: number;
        coverageUntil?: string;
        cpf?: string;
        name?: string;
        email?: string;
        phone?: string;
        providerBaseUrl?: string;
        defaultAgentId?: string;
        allowCreate?: boolean;
        providerPatientId?: string | null;
        holderCpf?: string | null;
        trialId?: string | null;
        /** Degustação (20261026210000): LSX tag "Degustação" instead of "Pagante". */
        lsxTag?: string | null;
        /** A Familiar extra person (vacancy 3 or 4 of FAMILY_PLUS_*), 20261023142100. */
        extraLife?: boolean;
        /** Binding from the LSX import not yet stamped in LSX, 20261024270300. */
        importedBinding?: boolean;
      };
      const samePaid = (paid: Paid | null): paid is Paid =>
        Boolean(
          paid &&
          paid.syncId === input.financial_provisioning_id &&
          paid.empresaId === input.empresa_id &&
          paid.productId === input.product_id &&
          paid.clientId === input.beneficiary_client_id,
        );
      const { data: statusData, error: statusError } = await userClient.rpc(
        "eva_patient_clinic_paid_status",
        { p_sync_id: input.financial_provisioning_id },
      );
      const paid = statusData as Paid | null;
      if (statusError || !samePaid(paid)) {
        fail(
          "clinic_paid_refused",
          statusError ? prefixedReason("paid_status_error", statusError) : "paid_scope_mismatch",
          { status: 403 },
        );
        throw new HttpError(403, "clinic_paid_forbidden", "Acesso pago não autorizado.");
      }
      if (paid.status === "IN_PROGRESS") return pendingResponse(request, "IN_PROGRESS");
      if (paid.status === "UNKNOWN" && input.reconcile_financial !== true) {
        fail("clinic_paid_pending", "paid_sync_unknown", { status: 202 });
        return pendingResponse(request, "UNKNOWN");
      }
      if (!["READY", "UNKNOWN", "VERIFIED"].includes(paid.status ?? "")) {
        fail("clinic_paid_refused", `paid_status_${failureReason(paid.status, "missing")}`, {
          status: 409,
        });
        throw new HttpError(409, "clinic_paid_invalid", "Acesso pago indisponível.");
      }
      const reconcile = paid.status !== "READY";
      const { data: claimData, error: paidClaimError } = await service.rpc(
        "eva_clinic_financial_sync_command",
        {
          p_sync_id: input.financial_provisioning_id,
          p_actor_user_id: user.id,
          p_action: "claim",
          p_input: { reconcile },
        },
      );
      const claimed = claimData as Paid | null;
      if (
        paidClaimError ||
        !samePaid(claimed) ||
        claimed.status !== (reconcile ? paid.status : "CLAIMED") ||
        claimed.providerBaseUrl !== providerBaseUrl ||
        claimed.defaultAgentId !== provider.defaultAgentId ||
        claimed.financialStatus !== "PAGANTE" ||
        ![203, 204, 206].includes(claimed.providerPlanId ?? 0) ||
        !isPatientCpf(claimed.cpf) ||
        typeof claimed.name !== "string" ||
        typeof claimed.coverageUntil !== "string" ||
        !/^[0-9a-f]{64}$/.test(claimed.financialVersion ?? "") ||
        typeof claimed.allowCreate !== "boolean"
      ) {
        fail(
          "clinic_paid_claim_invalid",
          paidClaimError
            ? prefixedReason("paid_claim_error", paidClaimError)
            : !samePaid(claimed)
              ? "paid_claim_scope_mismatch"
              : claimed.status !== (reconcile ? paid.status : "CLAIMED")
                ? `paid_claim_status_${failureReason(claimed.status, "missing")}`
                : claimed.providerBaseUrl !== providerBaseUrl ||
                    claimed.defaultAgentId !== provider.defaultAgentId
                  ? "paid_claim_provider_mismatch"
                  : claimed.financialStatus !== "PAGANTE"
                    ? "paid_claim_not_paying"
                    : ![203, 204, 206].includes(claimed.providerPlanId ?? 0)
                      ? "paid_claim_plan_unsupported"
                      : "paid_claim_fields_missing",
          { status: 503 },
        );
        throw new HttpError(503, "clinic_paid_claim_invalid", "Estado clínico pago indisponível.");
      }
      try {
        const planInput: Parameters<typeof syncClinicFinancialPlan>[2] = {
          clientId: input.beneficiary_client_id,
          cpf: claimed.cpf!,
          name: claimed.name!,
          financialStatus: "PAGANTE",
          providerPlanId: claimed.providerPlanId as 203 | 204 | 206,
          coverageUntil: claimed.coverageUntil!,
          version: claimed.financialVersion!,
          allowCreate: claimed.allowCreate!,
          // An LSX-imported binding (20261024270300) is stamped in LSX on this click,
          // under the same sync lease; it never creates a patient.
          ...(claimed.allowCreate || claimed.importedBinding === true
            ? { provisioningId: input.financial_provisioning_id }
            : {}),
          ...(claimed.importedBinding === true && !claimed.allowCreate
            ? { importedBinding: true }
            : {}),
          ...(claimed.email ? { email: claimed.email } : {}),
          ...(claimed.phone ? { phone: claimed.phone } : {}),
          ...(claimed.holderCpf ? { holderCpf: claimed.holderCpf } : {}),
          ...(claimed.trialId ? { trialId: claimed.trialId } : {}),
          ...(claimed.lsxTag === "TRIAL" ? { lsxTag: "TRIAL" as const } : {}),
          ...(claimed.providerPatientId
            ? { providerPatientId: Number(claimed.providerPatientId) }
            : {}),
        };
        let receipt;
        try {
          receipt = await syncClinicFinancialPlan(
            fetch,
            cfg,
            planInput,
            reconcile ? "reconcile" : "provision",
          );
        } catch (reconcileError) {
          // Plano já VERIFIED nesta versão financeira, mas a ficha na LSX mudou (tag,
          // plano, validade ou ativo): a Eva é a fonte da verdade e reaplica o mesmo
          // estado, sem criar paciente (o vínculo já existe). Antes o paciente ficava
          // preso em "em verificação" a cada clique.
          if (
            paid.status !== "VERIFIED" ||
            !(reconcileError instanceof Error) ||
            reconcileError.message !== "clinic_financial_plan_reconciliation_required"
          )
            throw reconcileError;
          logReuse(
            "clinic_paid_lsx_repaired",
            "verified_plan_reapplied",
            "A ficha do paciente na LSX estava diferente do plano pago; reapliquei o mesmo plano antes de abrir a consulta.",
            { outcome: "DRIFT" },
          );
          receipt = await syncClinicFinancialPlan(fetch, cfg, planInput, "provision");
        }
        const { data: recorded, error: recordError } = await service.rpc(
          "eva_clinic_financial_sync_command",
          {
            p_sync_id: input.financial_provisioning_id,
            p_actor_user_id: user.id,
            p_action: "finish",
            p_input: {
              financialVersion: claimed.financialVersion,
              providerPatientId: String(receipt.patientId),
              tagId: String(receipt.tagId),
              receiptHash: receipt.receiptHash,
            },
          },
        );
        if (
          recordError ||
          !samePaid(recorded as Paid | null) ||
          (recorded as Paid).status !== "VERIFIED"
        )
          throw new Error("clinic_paid_receipt_unconfirmed");
      } catch (syncError) {
        // Only our own fail codes / HTTP labels; never CPF, name or phone.
        console.error(
          JSON.stringify({
            event: "clinic_paid_sync_failed",
            code: syncError instanceof Error ? syncError.message.slice(0, 80) : "unknown",
            mode: reconcile ? "reconcile" : "provision",
          }),
        );
        fail("clinic_paid_sync_failed", failureReason(syncError, "sync_failed"), {
          context: { mode: reconcile ? "reconcile" : "provision" },
        });
        if (paid.status !== "VERIFIED") {
          try {
            const { error: unknownError } = await service.rpc("eva_clinic_financial_sync_command", {
              p_sync_id: input.financial_provisioning_id,
              p_actor_user_id: user.id,
              p_action: "unknown",
              p_input: {},
            });
            if (unknownError)
              fail("clinic_paid_sync_unknown_record_failed", prefixedReason("rpc", unknownError));
          } catch (recordError) {
            /* CLAIMED never permits a blind retry. */
            fail(
              "clinic_paid_sync_unknown_record_failed",
              prefixedReason("exception", recordError),
            );
          }
        }
        // LSX plan 206 may not accept a third or fourth dependent yet: say so
        // instead of the generic "em verificação".
        const code = syncError instanceof Error ? syncError.message : "";
        if (
          claimed.extraLife === true &&
          (code === CLINIC_PROVIDER_REJECTED || code === "clinic_patient_missing")
        )
          throw new HttpError(
            409,
            "clinic_extra_life_refused",
            "A clínica parceira ainda não aceitou a pessoa adicional do plano Familiar.",
          );
        // Plano já VERIFIED: nenhuma escrita incerta ficou para trás, então não há o
        // que "aguardar". Antes a resposta era UNKNOWN e o portal dizia "não
        // conseguimos confirmar se o atendimento foi aberto", sem consulta nenhuma.
        if (paid.status === "VERIFIED")
          throw new HttpError(
            503,
            "clinic_paid_check_failed",
            "Não conseguimos conferir seu plano na clínica parceira agora. Tente de novo em alguns minutos.",
          );
        return paid.status === "READY"
          ? unknownResponse(request)
          : pendingResponse(request, "UNKNOWN");
      }
    }

    // A provider enrollment is not a consultation or a payment. Only a live,
    // proof-bound patient request may claim the single enrollment operation.
    // No emergency/trial consumption is reserved until its LSX receipt exists.
    if (input.trial_provisioning_id) {
      const { data: trialData, error: trialError } = await userClient.rpc(
        "eva_patient_clinic_trial_status",
        { p_trial_id: input.trial_provisioning_id },
      );
      const trial = trialData as Trial | null;
      if (trialError || !sameTrial(input, trial)) {
        fail(
          "clinic_trial_refused",
          trialError ? prefixedReason("trial_status_error", trialError) : "trial_scope_mismatch",
          { status: 403 },
        );
        throw new HttpError(403, "clinic_trial_forbidden", "Degustação não autorizada.");
      }
      if (trial.status === "CLAIMED") return pendingResponse(request, "IN_PROGRESS");
      if (trial.status === "UNKNOWN" && input.reconcile_trial !== true) {
        fail("clinic_trial_pending", "trial_unknown", { status: 202 });
        return pendingResponse(request, "UNKNOWN");
      }
      if (!["READY", "UNKNOWN", "VERIFIED"].includes(trial.status ?? "")) {
        fail("clinic_trial_refused", `trial_status_${failureReason(trial.status, "missing")}`, {
          status: 409,
        });
        throw new HttpError(409, "clinic_trial_invalid", "Degustação indisponível.");
      }
      const reconcile = trial.status !== "READY";
      const { data: trialClaimData, error: trialClaimError } = await service.rpc(
        "eva_clinic_trial_provisioning_claim",
        {
          p_trial_id: input.trial_provisioning_id,
          p_actor_user_id: user.id,
          p_reconcile: reconcile,
        },
      );
      if (trialClaimError) {
        fail("clinic_trial_claim_failed", prefixedReason("trial_claim_error", trialClaimError), {
          status: 503,
        });
        throw new HttpError(503, "clinic_trial_claim_failed", "Falha ao preparar a degustação.");
      }
      const claimedTrial = trialClaimData as Trial | null;
      if (claimedTrial?.status === "IN_PROGRESS") return pendingResponse(request, "IN_PROGRESS");
      if (
        !sameTrial(input, claimedTrial) ||
        claimedTrial.status !== (reconcile ? trial.status : "CLAIMED") ||
        claimedTrial.providerBaseUrl !== providerBaseUrl ||
        claimedTrial.defaultAgentId !== provider.defaultAgentId ||
        !isPatientCpf(claimedTrial.cpf) ||
        typeof claimedTrial.name !== "string"
      ) {
        fail(
          "clinic_trial_claim_invalid",
          !sameTrial(input, claimedTrial)
            ? "trial_claim_scope_mismatch"
            : claimedTrial.status !== (reconcile ? trial.status : "CLAIMED")
              ? `trial_claim_status_${failureReason(claimedTrial.status, "missing")}`
              : claimedTrial.providerBaseUrl !== providerBaseUrl ||
                  claimedTrial.defaultAgentId !== provider.defaultAgentId
                ? "trial_claim_provider_mismatch"
                : "trial_claim_fields_missing",
          { status: 503 },
        );
        throw new HttpError(
          503,
          "clinic_trial_claim_invalid",
          "Estado da degustação indisponível.",
        );
      }
      try {
        const receipt = await provisionClinicalTrial(
          fetch,
          cfg,
          {
            trialId: input.trial_provisioning_id,
            name: claimedTrial.name,
            cpf: claimedTrial.cpf,
            providerPlanId: 207,
            ...(typeof claimedTrial.email === "string" ? { email: claimedTrial.email } : {}),
            ...(typeof claimedTrial.phone === "string" ? { phone: claimedTrial.phone } : {}),
          },
          reconcile ? "reconcile" : "provision",
        );
        const { data: receiptData, error: receiptError } = await service.rpc(
          "eva_clinic_trial_provisioning_complete",
          {
            p_trial_id: input.trial_provisioning_id,
            p_actor_user_id: user.id,
            p_status: "VERIFIED",
            p_provider_patient_id: String(receipt.patientId),
            p_degustacao_tag_id: String(receipt.degustacaoTagId),
            p_receipt_hash: receipt.receiptHash,
          },
        );
        if (
          receiptError ||
          (receiptData as Trial | null)?.status !== "VERIFIED" ||
          (receiptData as Trial | null)?.trialId !== input.trial_provisioning_id
        )
          throw new Error("clinic_trial_receipt_unconfirmed");
      } catch (trialSyncError) {
        // This catch used to be silent: the patient saw "em verificação" and
        // the log had nothing.
        fail("clinic_trial_provision_failed", failureReason(trialSyncError, "trial_failed"), {
          context: { mode: reconcile ? "reconcile" : "provision" },
        });
        if (trial.status !== "VERIFIED") {
          try {
            const { error: unknownError } = await service.rpc(
              "eva_clinic_trial_provisioning_complete",
              {
                p_trial_id: input.trial_provisioning_id,
                p_actor_user_id: user.id,
                p_status: "UNKNOWN",
                p_provider_patient_id: null,
                p_degustacao_tag_id: null,
                p_receipt_hash: null,
              },
            );
            if (unknownError)
              fail("clinic_trial_unknown_record_failed", prefixedReason("rpc", unknownError));
          } catch (recordError) {
            // Durable CLAIMED is non-repeatable even when receipt storage fails.
            fail("clinic_trial_unknown_record_failed", prefixedReason("exception", recordError));
          }
        }
        return trial.status === "READY"
          ? unknownResponse(request)
          : pendingResponse(request, "UNKNOWN");
      }
    }

    // An ACTIVE link may point at a visit LSX already ended (e.g. CANCELED).
    // Confirm with LSX history before the claim reuses it; proof closes it.
    const recheck = await recheckEmergencySessionBeforeReuse(
      { service, config: cfg },
      {
        actorUserId: user.id,
        empresaId: input.empresa_id,
        productId: input.product_id,
        beneficiaryClientId: input.beneficiary_client_id,
      },
    );
    const previousSessionClosed = recheck.outcome === "CANCELED" || recheck.outcome === "FINISHED";
    if (recheck.outcome === "OPEN" && recheck.attemptId) {
      try {
        await service.rpc("eva_clinic_emergency_session_open_confirmed", {
          p_attempt_id: recheck.attemptId,
        });
      } catch {
        // sem a prova gravada, a janela curta de reuso apenas expira antes
      }
    }

    const { data: claimData, error: claimError } = await service.rpc(
      "eva_clinic_emergency_session_claim",
      {
        p_actor_user_id: user.id,
        p_empresa_id: input.empresa_id,
        p_product_id: input.product_id,
        p_beneficiary_client_id: input.beneficiary_client_id,
        p_idempotency_key: input.idempotency_key,
      },
    );
    if (claimError) {
      fail("clinic_emergency_claim_failed", prefixedReason("claim_error", claimError), {
        status: 503,
      });
      throw new HttpError(503, "clinic_claim_failed", "Falha ao reservar a sessão.");
    }
    const claim = (claimData ?? {}) as Claim;

    if (claim.outcome === "ACTIVE" && claim.reused === true) {
      if (
        !isUuid(claim.attemptId) ||
        !isConsultationCode(claim.consultationCode) ||
        typeof claim.sessionUrl !== "string"
      ) {
        fail("clinic_emergency_claim_invalid", "reused_session_fields_missing", { status: 503 });
        throw new HttpError(503, "clinic_claim_invalid", "Estado clínico indisponível.");
      }
      const sessionUrl = providerSessionUrl(claim.sessionUrl, providerBaseUrl);
      logReuse(
        "clinic_emergency_session_reused",
        recheck.outcome === "OPEN" ? "reused_open_confirmed" : "reused_recent_session",
        recheck.outcome === "OPEN"
          ? "Reaproveitei a sessão de vídeo: a LSX confirmou que a consulta continua aberta."
          : "Reaproveitei a sessão de vídeo criada há menos de 45 minutos.",
        recheck,
      );
      return jsonResponse(request, 200, {
        ok: true,
        status: "ACTIVE",
        attemptId: claim.attemptId ?? null,
        consultationCode: claim.consultationCode,
        sessionUrl,
        reused: true,
        externalEffects: false,
      });
    }
    if (claim.outcome === "IN_PROGRESS" || claim.outcome === "UNKNOWN") {
      if (claim.outcome === "UNKNOWN")
        fail("clinic_emergency_pending", "previous_attempt_unknown", { status: 202 });
      return pendingResponse(request, claim.outcome);
    }
    if (
      claim.outcome === "DENIED" &&
      (claim.reason === "clinic_payment_received_required" ||
        claim.reason === "clinic_trial_provider_verification_required")
    ) {
      // No free visit left and no paid PA use: the portal points to the plans.
      fail("clinic_emergency_refused", failureReason(claim.reason, "benefit_unavailable"), {
        status: 409,
      });
      throw new HttpError(
        409,
        "clinic_benefit_unavailable",
        "Não há pronto atendimento disponível para este acesso.",
      );
    }
    if (
      claim.outcome !== "CLAIMED" ||
      !isUuid(claim.attemptId) ||
      !isPatientCpf(claim.patientCpf)
    ) {
      fail(
        "clinic_emergency_refused",
        claim.outcome !== "CLAIMED"
          ? `claim_${failureReason(claim.outcome, "missing")}_${failureReason(claim.reason, "no_reason")}`
          : !isUuid(claim.attemptId)
            ? "claim_attempt_invalid"
            : "claim_patient_document_invalid",
        { status: 409 },
      );
      throw new HttpError(409, "clinic_access_denied", "Acesso clínico indisponível.");
    }

    let providerInvoked = false;
    try {
      providerInvoked = true;
      const created = await mobmedical.createEmergencyConsultation(
        { cpf: claim.patientCpf, external_url: externalUrl },
        cfg,
      );
      const sessionUrl = providerSessionUrl(created.magic_link, providerBaseUrl);
      const { data: completedData, error: completedError } = await service.rpc(
        "eva_clinic_emergency_session_complete",
        {
          p_attempt_id: claim.attemptId,
          p_status: "ACTIVE",
          p_consultation_code: created.consultation_code,
          p_magic_link: sessionUrl,
          p_safe_error: null,
        },
      );
      const completed = (completedData ?? {}) as Completed;
      if (
        completedError ||
        completed.status !== "ACTIVE" ||
        !isUuid(completed.attemptId) ||
        completed.attemptId !== claim.attemptId ||
        !isConsultationCode(completed.consultationCode) ||
        completed.consultationCode !== created.consultation_code ||
        completed.sessionUrl !== sessionUrl
      ) {
        throw new Error("emergency_completion_mismatch");
      }
      const noPrevious = recheck.outcome === "NONE" && recheck.reason === "no_active_session";
      logReuse(
        "clinic_emergency_session_created",
        previousSessionClosed
          ? "new_session_previous_closed"
          : noPrevious
            ? "new_session_no_previous"
            : "new_session_previous_expired",
        previousSessionClosed
          ? "Criei uma nova sessão de vídeo com link novo: a LSX confirmou que a anterior já tinha terminado."
          : noPrevious
            ? "Criei uma nova sessão de vídeo: não havia sessão anterior em aberto."
            : "Criei uma nova sessão de vídeo com link novo: a anterior passou de 45 minutos sem prova de estar aberta na LSX e foi expirada.",
        recheck,
      );
      return jsonResponse(request, 200, {
        ok: true,
        status: "ACTIVE",
        attemptId: claim.attemptId,
        consultationCode: created.consultation_code,
        sessionUrl,
        created: created.created,
        reused: false,
        ...(previousSessionClosed ? { previousSessionClosed: true } : {}),
        externalEffects: true,
      });
    } catch (providerError) {
      // This catch used to be silent: the LSX error (or our receipt mismatch)
      // now has a reason code in the log.
      fail("clinic_emergency_provider_failed", failureReason(providerError, "provider_failed"), {
        status: providerInvoked ? 202 : 503,
      });
      if (!providerInvoked)
        throw new HttpError(503, "clinic_provider_unavailable", "Sessão clínica indisponível.");
      try {
        const { error: unknownError } = await service.rpc("eva_clinic_emergency_session_complete", {
          p_attempt_id: claim.attemptId,
          p_status: "UNKNOWN",
          p_consultation_code: null,
          p_magic_link: null,
          p_safe_error: "provider_outcome_unknown",
        });
        if (unknownError)
          fail("clinic_emergency_unknown_record_failed", prefixedReason("rpc", unknownError));
      } catch (recordError) {
        // A failed receipt remains non-repeatable: reconciliation owns the next action.
        fail("clinic_emergency_unknown_record_failed", prefixedReason("exception", recordError));
      }
      return unknownResponse(request);
    }
  } catch (error) {
    return errorResponse(request, error);
  }
});
