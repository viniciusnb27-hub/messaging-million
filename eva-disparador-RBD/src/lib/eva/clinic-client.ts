import { useMutation, useQuery, useQueryClient, type QueryClient } from "@tanstack/react-query";
import { useEffect } from "react";
import { supabase } from "@/integrations/supabase/client";
import type { EvaRpcName } from "@/integrations/supabase/rpc";
import { createRpcCaller } from "@/lib/eva/rpc";
import { fetchEvaProductByCode } from "@/lib/eva/operating-core";
import { usePatientCompatibleAuth as useAuth } from "@/hooks/usePatientAuth";
import { isPatientBffEnabled, patientDataRequest } from "@/lib/patient-auth-client";
import { getSelectedEmpresaId } from "@/lib/empresa-selection";
import {
  CLIENT_SLOTS_STALE_MS,
  CLIENT_SPECIALTIES_STALE_MS,
  normalizeDoctors,
  normalizeSlots,
  normalizeSpecialties,
} from "@/lib/eva/clinic-catalog";

const callRpc = createRpcCaller("eva_clinic_rpc_failed");

async function rpc<T>(name: EvaRpcName, args: Record<string, unknown> = {}) {
  if (isPatientBffEnabled()) return patientDataRequest<T>("rpc", name, args);
  return callRpc<T>(name, args);
}

export async function invokePatientFunction(
  name: string,
  options: { body: Record<string, unknown> },
) {
  if (!isPatientBffEnabled()) return supabase.functions.invoke(name, options);
  try {
    return {
      data: await patientDataRequest<Record<string, unknown>>("function", name, options.body),
      error: null,
    };
  } catch (error) {
    return { data: null, error };
  }
}

/**
 * True when the server refused the clinical read of a family member because
 * the plan does not cover that person (BFF code or database message). The
 * refusal is correct; the screen only has to explain it.
 */
export function isClinicCoverageDenied(error: unknown): boolean {
  const message = error instanceof Error ? error.message : typeof error === "string" ? error : "";
  return message === "operation_denied" || /clinical access denied/i.test(message);
}

export type ClientHealthSnapshot = {
  snapshotClass: "EVA_CLIENT_HEALTH";
  empresaId: string;
  productId: string;
  accessRole: "HOLDER" | "DEPENDENT";
  canViewPayments: boolean;
  responsibleClientId?: string | null;
  beneficiaryClientId: string;
  relationships: Array<Record<string, unknown>>;
  entitlements: Array<Record<string, unknown>>;
  appointmentRequests: Array<Record<string, unknown>>;
  appointments: Array<Record<string, unknown>>;
  clinicalDataBoundary: "MINIMUM_OPERATIONAL_ONLY";
  externalEffects: false;
  generatedAt: string;
};

export type ClinicPatientReadiness = {
  status:
    | "AUTH_LINK_REQUIRED"
    | "IDENTITY_REQUIRED"
    | "PROVIDER_VERIFICATION_REQUIRED"
    | "PROVIDER_NOT_READY"
    | "RECONCILIATION_PENDING"
    | "PAYMENT_REQUIRED"
    | "READY_TO_REQUEST";
  beneficiaryClientId: string | null;
  authLinked: boolean;
  identityPresent: boolean;
  providerVerified: boolean;
  providerConfigured: boolean;
  trialAvailable: boolean;
  paidBenefitRecorded: boolean;
  sessionStatus?: "COMMIT_PENDING" | "ACTIVE" | "UNKNOWN" | null;
  /** Só esta flag sai para o paciente (eva.portal_popup_fila_video); ausente = desligada. */
  featureFlags?: { portalPopupFilaVideo?: boolean };
  canRequest: boolean;
  eligibilityConfirmed: false;
  externalEffects: false;
};

export type ClientPaymentSnapshot = {
  snapshotClass: "EVA_CLIENT_PAYMENTS";
  empresaId: string;
  productId: string;
  open: Array<{
    installmentNumber: number;
    dueDate: string;
    amountCents: number;
    status: "pending" | "overdue";
    paymentUrl: string | null;
    reusedExistingCharge: boolean;
  }>;
  paid: Array<{
    installmentNumber: number;
    amountCents: number;
    paidAt: string;
    status: "confirmed";
  }>;
  externalEffects: false;
  generatedAt: string;
};

type PatientPortalClinicScope = {
  empresaId: string;
  productId: string;
  product: { id: string; code: string };
  beneficiaryClientId?: string;
};

type PatientPortalAccountOnlyState = {
  accountOnly: true;
  clinicLinkPending: true;
  product?: undefined;
};

export function isPatientPortalAccountOnlyState(
  scope: unknown,
): scope is PatientPortalAccountOnlyState {
  if (!scope || typeof scope !== "object") return false;
  const state = scope as Record<string, unknown>;
  return state.accountOnly === true && state.clinicLinkPending === true;
}

export function isSafePaymentUrl(value: unknown): value is string {
  if (typeof value !== "string" || !value.trim()) return false;
  try {
    const url = new URL(value);
    return (
      url.protocol === "https:" &&
      ["www.asaas.com", "asaas.com"].includes(url.hostname) &&
      !url.username &&
      !url.password &&
      !url.port &&
      !url.hash
    );
  } catch {
    return false;
  }
}

export function clinicOnboardingMessage(status: ClinicPatientReadiness["status"]) {
  const messages: Record<ClinicPatientReadiness["status"], string> = {
    AUTH_LINK_REQUIRED:
      "Seu acesso está sendo preparado. Assim que a confirmação for concluída, atualize esta página para consultar seus benefícios e atendimentos.",
    IDENTITY_REQUIRED:
      "A identificação deste beneficiário ainda precisa ser conferida. Solicite à equipe MobiMedical a conclusão do cadastro antes de iniciar o atendimento.",
    PROVIDER_VERIFICATION_REQUIRED:
      "O vínculo deste beneficiário com o serviço de atendimento ainda precisa de verificação pela equipe MobiMedical. A disponibilidade do teste grátis ou benefício será conferida após essa etapa.",
    PROVIDER_NOT_READY:
      "O serviço de atendimento está aguardando liberação operacional. Entre em contato com a equipe MobiMedical.",
    RECONCILIATION_PENDING:
      "Seu pedido anterior de atendimento ainda está sendo conferido com a clínica. Aguarde 5 minutos e toque em Atualizar para pedir de novo. Se continuar assim, chame a equipe MobiMedical no WhatsApp.",
    PAYMENT_REQUIRED:
      "O teste grátis já foi utilizado e ainda não há benefício pago disponível para esta solicitação. A equipe MobiMedical pode conferir seu plano e pagamento.",
    READY_TO_REQUEST:
      "Cadastro conferido. A disponibilidade do teste grátis ou benefício será confirmada ao solicitar o atendimento.",
  };
  return messages[status];
}

async function resolveClientScope(
  userId: string | undefined,
  selectedEmpresaId: string | null,
): Promise<PatientPortalClinicScope | PatientPortalAccountOnlyState> {
  if (!userId) throw new Error("Entre na sua conta para solicitar atendimento.");
  const self = await rpc<{
    contexts: Array<{ empresaId: string; productId: string; beneficiaryClientId: string }>;
    externalEffects: false;
  }>("eva_clinic_patient_self_context");
  if (self?.externalEffects !== false || !Array.isArray(self.contexts))
    throw new Error("Não foi possível conferir o vínculo do paciente.");
  // A backoffice selection is not the patient's clinical identity. Prefer the
  // single server-authorized patient context even when a staff tenant is saved.
  const own =
    self.contexts.length === 1
      ? self.contexts
      : self.contexts.filter(
          (scope) => !selectedEmpresaId || scope.empresaId === selectedEmpresaId,
        );
  if (own.length === 1)
    return { ...own[0], product: { id: own[0].productId, code: "MOBIMEDICAL" } };
  if (self.contexts.length > 0)
    throw new Error(
      "Mais de um vínculo clínico encontrado. Solicite à equipe a conferência do vínculo antes de continuar.",
    );
  const accountStatus = await rpc<{
    accountOnly?: boolean;
    clinicLinkPending?: boolean;
    externalEffects?: false;
  } | null>("eva_patient_portal_self_registration_status");
  if (accountStatus?.externalEffects !== undefined && accountStatus.externalEffects !== false)
    throw new Error("Não foi possível conferir o vínculo do atendimento.");
  if (accountStatus?.accountOnly === true && accountStatus.clinicLinkPending === true)
    return { accountOnly: true, clinicLinkPending: true };
  if (
    accountStatus &&
    (typeof accountStatus.accountOnly !== "boolean" ||
      typeof accountStatus.clinicLinkPending !== "boolean")
  )
    throw new Error("Não foi possível conferir o vínculo do atendimento.");
  if (
    isPatientBffEnabled() ||
    !selectedEmpresaId ||
    getSelectedEmpresaId(userId) !== selectedEmpresaId
  )
    throw new Error("Conclua a vinculação do seu cadastro MobiMedical para acessar o atendimento.");
  const operations = await rpc<Array<{ empresa_id?: string; role?: string }>>("eva_my_operations");
  const empresaId = operations.find(
    (operation) => operation?.empresa_id === selectedEmpresaId,
  )?.empresa_id;
  if (!empresaId) throw new Error("Nenhuma empresa autorizada encontrada para esta sessão.");

  const product = await fetchEvaProductByCode("MOBIMEDICAL");
  if (!product?.id) throw new Error("Produto MobiMedical indisponível no contexto atual.");
  return { empresaId, productId: product.id, product };
}

// Every patient read crosses the BFF proxy, which costs several server round
// trips, so the clinical scope is read once and shared by the health, payment,
// appointment and pronto atendimento calls instead of being read again by each.
// The server still authorizes every call; this cache only avoids repeating a
// read whose answer changes when the clinic link changes. An account-only
// answer is never reused, so the portal notices the link as soon as it exists.
export const CLINIC_SCOPE_QUERY_KEY = "eva-clinic-scope";
const CLINIC_SCOPE_STALE_MS = 5 * 60_000;

export function fetchClientScope(
  queryClient: QueryClient,
  userId: string | undefined,
  selectedEmpresaId: string | null,
) {
  return queryClient.fetchQuery({
    queryKey: [CLINIC_SCOPE_QUERY_KEY, userId, selectedEmpresaId],
    queryFn: () => resolveClientScope(userId, selectedEmpresaId),
    retry: false,
    staleTime: (query) =>
      isPatientPortalAccountOnlyState(query.state.data) ? 0 : CLINIC_SCOPE_STALE_MS,
  });
}

/** "Atualizar" asks the scope again too (a new clinic link, a revoked one). */
export function invalidateClientScope(queryClient: QueryClient) {
  return queryClient.invalidateQueries({ queryKey: [CLINIC_SCOPE_QUERY_KEY] });
}

export function useClientHealthPortal(beneficiaryClientId?: string | null) {
  const { user } = useAuth();
  const selectedEmpresaId = getSelectedEmpresaId(user?.id);
  const queryClient = useQueryClient();
  return useQuery({
    queryKey: ["eva-client-health", user?.id, selectedEmpresaId, beneficiaryClientId],
    enabled: Boolean(user?.id),
    staleTime: 10_000,
    queryFn: async () => {
      const scope = await fetchClientScope(queryClient, user?.id, selectedEmpresaId);
      if ("accountOnly" in scope) return { ...scope, readiness: null, snapshot: null };
      const readiness = await rpc<ClinicPatientReadiness>("eva_clinic_patient_readiness", {
        p_empresa_id: scope.empresaId,
        p_product_id: scope.productId,
        p_beneficiary_client_id: beneficiaryClientId ?? null,
      });
      if (!readiness || readiness.externalEffects !== false || !readiness.status)
        throw new Error(
          "Não foi possível conferir seu cadastro. Atualize o portal para tentar novamente.",
        );
      if (!readiness.authLinked) return { ...scope, readiness, snapshot: null };
      const snapshot = await rpc<ClientHealthSnapshot>("eva_client_health_snapshot", {
        p_empresa_id: scope.empresaId,
        p_product_id: scope.productId,
        p_beneficiary_client_id: beneficiaryClientId ?? null,
      });
      return { ...scope, readiness, snapshot };
    },
  });
}

export function useClientPaymentPortal(enabled = true) {
  const { user } = useAuth();
  const selectedEmpresaId = getSelectedEmpresaId(user?.id);
  const queryClient = useQueryClient();
  return useQuery({
    queryKey: ["eva-client-payments", user?.id, selectedEmpresaId],
    enabled: Boolean(user?.id) && enabled,
    staleTime: 10_000,
    queryFn: async () => {
      const scope = await fetchClientScope(queryClient, user?.id, selectedEmpresaId);
      if (isPatientPortalAccountOnlyState(scope))
        throw new Error("O vínculo do atendimento ainda está em preparação.");
      const snapshot = await rpc<ClientPaymentSnapshot>("eva_client_payment_snapshot", {
        p_empresa_id: scope.empresaId,
        p_product_id: scope.productId,
      });
      if (
        !snapshot ||
        snapshot.externalEffects !== false ||
        !Array.isArray(snapshot.open) ||
        !Array.isArray(snapshot.paid)
      )
        throw new Error("Não foi possível carregar seus pagamentos.");
      return snapshot;
    },
  });
}

export type ClinicCatalogScope = {
  empresaId: string;
  productId: string;
  beneficiaryClientId: string;
};

export type ClinicEmergencySessionResult =
  | { ok: true; status: "ACTIVE"; sessionUrl: string; reused: boolean }
  | { ok: false; status: "IN_PROGRESS" | "UNKNOWN" };

export type ClinicTrialPreparation = {
  trialId: string;
  status: "READY" | "VERIFIED" | "UNKNOWN" | "IN_PROGRESS";
  empresaId: string;
  productId: string;
  clientId: string;
  providerPlanId: 207;
  externalEffects: false;
};

export function useClinicPatientTrial() {
  const { user } = useAuth();
  const queryClient = useQueryClient();
  return useMutation({
    retry: false,
    mutationFn: async (): Promise<ClinicTrialPreparation> => {
      if (!user?.id || !isPatientBffEnabled()) throw new Error("patient_trial_unavailable");
      const result = await rpc<ClinicTrialPreparation>("eva_patient_clinic_trial_prepare", {
        p_consent_accepted: true,
      });
      if (
        !result ||
        typeof result.trialId !== "string" ||
        result.providerPlanId !== 207 ||
        result.externalEffects !== false ||
        !["READY", "VERIFIED", "UNKNOWN", "IN_PROGRESS"].includes(result.status) ||
        typeof result.empresaId !== "string" ||
        typeof result.productId !== "string" ||
        typeof result.clientId !== "string"
      )
        throw new Error("patient_trial_invalid");
      return result;
    },
    // A prepared trial goes straight to the session request, which refreshes
    // readiness when it settles. Refreshing here too only raced that request
    // with three more proxy calls; the in-progress answer still refreshes.
    onSuccess: (result) => {
      if (result.status === "IN_PROGRESS")
        void queryClient.invalidateQueries({ queryKey: ["eva-client-health"] });
    },
  });
}

export function useClinicPatientPaidPreparation() {
  const { user } = useAuth();
  return useMutation({
    retry: false,
    mutationFn: async () => {
      if (!user?.id || !isPatientBffEnabled()) throw new Error("patient_paid_unavailable");
      const result = await rpc<{
        syncId: string;
        status: string;
        empresaId: string;
        productId: string;
        clientId: string;
        financialVersion: string;
        externalEffects: false;
      }>("eva_patient_clinic_paid_prepare", { p_consent_accepted: true });
      if (
        !result ||
        result.externalEffects !== false ||
        !["READY", "VERIFIED", "UNKNOWN", "IN_PROGRESS"].includes(result.status) ||
        ![result.syncId, result.empresaId, result.productId, result.clientId].every(
          (value) => typeof value === "string" && /^[0-9a-f-]{36}$/i.test(value),
        ) ||
        !/^[0-9a-f]{64}$/.test(result.financialVersion)
      )
        throw new Error("patient_paid_preparation_invalid");
      return result;
    },
  });
}

export function useClinicPatientTrialEligibility(enabled = true) {
  const { user } = useAuth();
  return useQuery({
    queryKey: ["eva-clinic-patient-trial-eligibility", user?.id],
    enabled: Boolean(user?.id && isPatientBffEnabled() && enabled),
    retry: false,
    staleTime: 10_000,
    queryFn: async () => {
      const result = await rpc<{
        eligible: boolean;
        trialAvailable: boolean;
        providerPlanId: 207;
        externalEffects: false;
      }>("eva_patient_clinic_trial_eligibility");
      if (
        !result ||
        result.externalEffects !== false ||
        result.providerPlanId !== 207 ||
        typeof result.eligible !== "boolean" ||
        typeof result.trialAvailable !== "boolean"
      )
        throw new Error("patient_trial_status_invalid");
      return result;
    },
  });
}

export function isSafeEmergencySessionUrl(value: unknown): value is string {
  if (typeof value !== "string" || !value.trim()) return false;
  try {
    const url = new URL(value);
    return url.protocol === "https:" && !url.username && !url.password && !url.hash;
  } catch {
    return false;
  }
}

export class ClinicEmergencySessionError extends Error {
  /** NO_COVERAGE: no free visit left and no paid PA use (clinic_benefit_unavailable). */
  constructor(public readonly reason: "NO_COVERAGE" | "EXTRA_LIFE_REFUSED" | null = null) {
    super("O pronto atendimento não está disponível agora. Atualize o portal e tente novamente.");
    this.name = "ClinicEmergencySessionError";
  }
}

export function useClinicEmergencySession() {
  const { user } = useAuth();
  const queryClient = useQueryClient();
  return useMutation({
    retry: false,
    mutationFn: async (
      input: ClinicCatalogScope & {
        trialProvisioningId?: string;
        reconcileTrial?: boolean;
        financialProvisioningId?: string;
        reconcileFinancial?: boolean;
      },
    ): Promise<ClinicEmergencySessionResult> => {
      const {
        trialProvisioningId,
        reconcileTrial,
        financialProvisioningId,
        reconcileFinancial,
        ...scope
      } = input;
      const authorized = await fetchClientScope(
        queryClient,
        user?.id,
        getSelectedEmpresaId(user?.id),
      );
      if (isPatientPortalAccountOnlyState(authorized)) throw new ClinicEmergencySessionError();
      if (authorized.empresaId !== scope.empresaId || authorized.productId !== scope.productId)
        throw new ClinicEmergencySessionError();
      const { data, error } = await invokePatientFunction("eva-clinic-emergency-session", {
        body: {
          empresa_id: scope.empresaId,
          product_id: scope.productId,
          beneficiary_client_id: scope.beneficiaryClientId,
          idempotency_key: crypto.randomUUID(),
          ...(trialProvisioningId ? { trial_provisioning_id: trialProvisioningId } : {}),
          ...(reconcileTrial ? { reconcile_trial: true } : {}),
          ...(financialProvisioningId
            ? { financial_provisioning_id: financialProvisioningId }
            : {}),
          ...(reconcileFinancial ? { reconcile_financial: true } : {}),
        },
      });
      if (error instanceof Error && error.message === "clinic_benefit_unavailable")
        throw new ClinicEmergencySessionError("NO_COVERAGE");
      // LSX did not accept a Familiar extra person (plan 206 limit), 20261023142100.
      if (error instanceof Error && error.message === "clinic_extra_life_refused")
        throw new ClinicEmergencySessionError("EXTRA_LIFE_REFUSED");
      if (error || !data || typeof data !== "object") throw new ClinicEmergencySessionError();
      if (
        data.ok === true &&
        data.status === "ACTIVE" &&
        isSafeEmergencySessionUrl(data.sessionUrl)
      ) {
        return {
          ok: true,
          status: "ACTIVE",
          sessionUrl: data.sessionUrl,
          reused: data.reused === true,
        };
      }
      if (data.status === "IN_PROGRESS" || data.status === "UNKNOWN") {
        return { ok: false, status: data.status };
      }
      throw new ClinicEmergencySessionError();
    },
    // A refusal may follow the server closing an old (canceled or expired)
    // visit, so readiness is refreshed after errors too. The refresh is not
    // awaited: an awaited hook-level onSettled runs before the caller's
    // onSuccess, which held the opening of the consultation link behind three
    // more proxy calls. An opened session needs no refresh (the page leaves).
    onSettled: (result) => {
      if (result?.ok === true) return;
      void queryClient.invalidateQueries({ queryKey: ["eva-client-health"] });
    },
  });
}

type ClinicCatalogAction = "specialties" | "business_days" | "available_times" | "doctors";
type ClinicCatalogFilters = { specialty?: string; date?: string; time?: string };

function clinicCatalogQuery<T>(
  userId: string | undefined,
  scope: ClinicCatalogScope | undefined,
  action: ClinicCatalogAction,
  filters: ClinicCatalogFilters,
) {
  return {
    queryKey: ["eva-clinic-catalog", userId, scope, action, filters],
    // Fonte única ao vivo da LSX (eva-clinic-catalog). Especialidades com
    // cache curto; dias, horários e médicos quase sem cache.
    staleTime: action === "specialties" ? CLIENT_SPECIALTIES_STALE_MS : CLIENT_SLOTS_STALE_MS,
    queryFn: async (): Promise<T[]> => {
      if (!scope) throw new Error("Selecione o beneficiário para consultar a agenda.");
      const { data, error } = await invokePatientFunction("eva-clinic-catalog", {
        body: {
          empresa_id: scope.empresaId,
          product_id: scope.productId,
          beneficiary_client_id: scope.beneficiaryClientId,
          action,
          ...filters,
        },
      });
      if (error || data?.ok !== true || !Array.isArray(data?.result)) {
        throw new Error("Não foi possível consultar a agenda. Tente atualizar em instantes.");
      }
      // Same normalization as the Edge, so every screen reads one shape.
      const normalized =
        action === "specialties"
          ? normalizeSpecialties(data.result)
          : action === "doctors"
            ? normalizeDoctors(data.result)
            : normalizeSlots(data.result);
      return normalized as T[];
    },
  };
}

export function useClinicCatalog<T>(
  scope: ClinicCatalogScope | undefined,
  action: ClinicCatalogAction,
  filters: ClinicCatalogFilters = {},
  enabled = true,
) {
  const { user } = useAuth();
  return useQuery({
    ...clinicCatalogQuery<T>(user?.id, scope, action, filters),
    enabled: Boolean(user?.id && scope && enabled),
    retry: false,
  });
}

/** Quantos dias têm os horários pré-carregados assim que a lista de dias chega. */
export const CLINIC_TIMES_PREFETCH_DAYS = 3;

/**
 * Pré-carrega, em paralelo, os horários dos primeiros dias da especialidade: quando o paciente
 * escolhe a data, os horários já estão lá. Mesma chave e mesma busca do useClinicCatalog; a
 * conferência ao vivo antes de confirmar/cobrar continua igual.
 */
export function usePrefetchClinicTimes(
  scope: ClinicCatalogScope | undefined,
  specialty: string,
  days: string[] | undefined,
) {
  const { user } = useAuth();
  const queryClient = useQueryClient();
  const first = (days ?? []).slice(0, CLINIC_TIMES_PREFETCH_DAYS).join(",");
  useEffect(() => {
    if (!user?.id || !scope || !specialty || !first) return;
    for (const date of first.split(","))
      void queryClient.prefetchQuery(
        clinicCatalogQuery<string>(user.id, scope, "available_times", { specialty, date }),
      );
  }, [queryClient, user?.id, scope, specialty, first]);
}

/** Agenda fresca, sem cache: conferência de última hora antes de cobrar. */
export async function fetchClinicAvailableTimes(
  scope: ClinicCatalogScope,
  specialty: string,
  date: string,
): Promise<string[]> {
  const { data, error } = await invokePatientFunction("eva-clinic-catalog", {
    body: {
      empresa_id: scope.empresaId,
      product_id: scope.productId,
      beneficiary_client_id: scope.beneficiaryClientId,
      action: "available_times",
      specialty,
      date,
    },
  });
  if (error || data?.ok !== true || !Array.isArray(data?.result))
    throw new Error("Não foi possível consultar a agenda. Tente atualizar em instantes.");
  return normalizeSlots(data.result);
}

export function useClientAppointmentRequest() {
  const { user } = useAuth();
  const selectedEmpresaId = getSelectedEmpresaId(user?.id);
  const queryClient = useQueryClient();
  return useMutation({
    retry: false,
    mutationFn: async (input: {
      beneficiaryClientId: string;
      specialty: string;
      date: string;
      time: string;
      doctor?: string | null;
    }) => {
      const scope = await fetchClientScope(queryClient, user?.id, selectedEmpresaId);
      if (isPatientPortalAccountOnlyState(scope))
        throw new Error("O vínculo do atendimento ainda está em preparação.");
      return rpc<Record<string, unknown>>("eva_clinic_appointment_request", {
        p_empresa_id: scope.empresaId,
        p_product_id: scope.productId,
        p_beneficiary_client_id: input.beneficiaryClientId,
        p_specialty: input.specialty,
        p_date: input.date,
        p_time: input.time,
        p_doctor: input.doctor ?? null,
        p_idempotency_key: crypto.randomUUID(),
      });
    },
    onSuccess: async () => {
      await queryClient.invalidateQueries({ queryKey: ["eva-client-health"] });
    },
  });
}

export async function recheckClientAppointment(requestId: string, commit = false) {
  const { data, error } = await invokePatientFunction("eva-clinic-appointment", {
    body: {
      request_id: requestId,
      action: commit ? "commit" : "recheck",
    },
  });
  if (error)
    throw new Error(
      "Não foi possível verificar a solicitação. Consulte seu estado antes de tentar novamente.",
    );
  if (!data || typeof data !== "object" || data.ok !== true || data.status === "UNKNOWN") {
    throw new ClinicAppointmentCheckError(data?.status === "UNKNOWN" ? "UNKNOWN" : "NOT_CONFIRMED");
  }
  return data as Record<string, unknown>;
}

export class ClinicAppointmentCheckError extends Error {
  constructor(readonly status: "UNKNOWN" | "NOT_CONFIRMED") {
    super(
      status === "UNKNOWN"
        ? "Resultado indeterminado. Aguarde reconciliação; não repita a solicitação automaticamente."
        : "A verificação não confirmou a solicitação. Consulte seu estado antes de tentar novamente.",
    );
    this.name = "ClinicAppointmentCheckError";
  }
}
