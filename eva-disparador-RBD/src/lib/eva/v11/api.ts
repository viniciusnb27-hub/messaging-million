import { useMutation, useQuery, type UseQueryOptions } from "@tanstack/react-query";
import { supabase } from "@/integrations/supabase/client";
import type {
  EvaIntegrationsReadinessSummary,
  EvaOrchestraReadinessSummary,
} from "@/lib/eva/v11/read-models";
import {
  isIntegrationConnectionResult,
  type IntegrationConnectionProvider,
  type IntegrationConnectionResult,
  type IntegrationLastEvents,
} from "@/lib/eva/v11/integration-connections";
import { createRpcCaller } from "@/lib/eva/rpc";

export const EVA_V11_READ_MODELS = [
  "eva_my_runtime_context",
  "eva_seller_workspace_summary",
  "eva_seller_action_queue",
  "eva_seller_stage_options",
  "eva_seller_lead_timeline",
  "eva_sales_preview_seller_period",
  "eva_supervisor_commercial_summary",
  "eva_supervisor_customer_list",
  "eva_team_management_summary",
  "eva_person_360",
  "eva_unit_360",
  "eva_hr_summary",
  "eva_goals_summary",
  "eva_management_dre",
  "eva_nfse_overview",
  "eva_nfse_file_get",
  "eva_nfse_certificate_status",
  "eva_finance_command_center",
  "eva_finance_contract_fines_manual_collection",
  "eva_business_units_summary",
  "eva_finance_centers_summary",
  "eva_finance_cost_center_config",
  "eva_finance_cost_center_result",
  "eva_debt_summary",
  "eva_cash_forecast",
  "eva_budget_vs_actual",
  "eva_franchise_management_summary",
  "eva_franchise_finance_summary",
  "eva_franchise_customers",
  "eva_franchise_bi_summary",
  "eva_tender_summary",
  "eva_executive_bi_summary",
  "eva_clevel_bi_by_product",
  "eva_clevel_bi_by_customer",
] as const;

export const EVA_V11_COMMANDS = [
  "eva_seller_set_next_action",
  "eva_seller_set_opportunity_value",
  "eva_seller_set_stage",
  "eva_finance_submit_internal_receipt",
  "eva_nfse_settings_save",
  "eva_nfse_retry",
  "eva_nfse_set_certificate",
  "eva_finance_submit_expense",
  "eva_finance_create_expense",
  "eva_finance_review_financial_approval",
  "eva_finance_reverse_internal_payment",
  "eva_finance_weekly_close_submit",
  "eva_finance_weekly_close_validate",
  "eva_finance_publish_business_calendar",
  "eva_finance_weekly_compensation_configure",
  "eva_finance_period_transition",
  "eva_hr_update_salary",
  "eva_finance_create_debt",
  "eva_finance_register_debt_payment",
  "eva_goals_publish_plan",
  "eva_company_goal_set",
  "eva_franchise_calculate_month_close",
  "eva_franchise_submit_invoice",
  "eva_tender_approve_commission_pool",
  "eva_bi_product_monthly_refresh",
  "eva_finance_cost_center_setup_defaults",
  "eva_finance_cost_center_save",
  "eva_finance_cost_allocation_set",
] as const;

export type EvaV11ReadModelName = (typeof EVA_V11_READ_MODELS)[number];
export type EvaV11CommandName = (typeof EVA_V11_COMMANDS)[number];
export type EvaV11RpcArgs = Record<string, unknown>;

async function getEvaProductConfigurationSummary<T>(
  empresaId: string,
  surface: "integrations" | "orchestra",
) {
  const { data, error } = await supabase.functions.invoke("integration-readiness", {
    body: { empresa_id: empresaId, surface },
  });
  if (error) {
    throw new Error(error.message || "eva_integration_readiness_failed");
  }
  return data as T;
}

export function useEvaIntegrationsReadiness(empresaId: string | null | undefined) {
  return useQuery({
    queryKey: ["eva-product-configuration", empresaId, "integrations"],
    enabled: Boolean(empresaId),
    staleTime: 30_000,
    retry: false,
    queryFn: () =>
      getEvaProductConfigurationSummary<EvaIntegrationsReadinessSummary>(
        empresaId!,
        "integrations",
      ),
  });
}

export type VoiceCanaryFeatureFlagResult = {
  enabled: boolean;
  config: Record<string, never>;
};

/**
 * A narrow C-Level command: it makes inbound voice eligible for the existing
 * governed worker. It neither arms provider egress nor sends a message.
 */
export function useVoiceCanaryFeatureFlag(empresaId: string | null | undefined) {
  return useMutation({
    mutationFn: async () => {
      if (!empresaId) throw new Error("voice_canary_empresa_required");
      return rpc<VoiceCanaryFeatureFlagResult>("eva_admin_set_feature_flag", {
        p_empresa_id: empresaId,
        p_flag_key: "eva.voice_transcription",
        p_enabled: true,
        p_allowed_user_ids: null,
        p_allowed_position_keys: null,
        p_allowed_business_unit_ids: null,
        p_reason: "Canário controlado Chip06 para transcrição central EVA/ElevenLabs",
      });
    },
  });
}

/** Arms exactly one inbound audio for the approved C-Level test number. */
export function useArmNextInboundVoice(empresaId: string | null | undefined) {
  return useMutation({
    mutationFn: async () => {
      if (!empresaId) throw new Error("voice_canary_empresa_required");
      const { data, error } = await supabase.functions.invoke("elevenlabs-voice-control", {
        body: {
          action: "arm_next_inbound",
          empresa_id: empresaId,
          destination_phone: "+5541992345678",
          reason: "Teste controlado de áudio inbound EVA/ElevenLabs",
        },
      });
      if (error) throw new Error(error.message || "voice_next_inbound_arm_failed");
      return data as { ok: true; state: "armed"; destination_phone: string };
    },
  });
}

/**
 * Creates one 15-minute spontaneous/receptive reply scope for the pre-approved
 * test destination. The server chooses the device and agent; this hook never
 * receives either identifier or a provider credential.
 */
export function useAuthorizeOneReactiveVoiceReply(empresaId: string | null | undefined) {
  return useMutation({
    mutationFn: async () => {
      if (!empresaId) throw new Error("voice_canary_empresa_required");
      const { data, error } = await supabase.functions.invoke("elevenlabs-voice-control", {
        body: {
          action: "authorize_one_reactive_reply",
          empresa_id: empresaId,
          destination_phone: "+5541992345678",
          reason: "Canário C-Level: uma resposta reativa após áudio de teste",
        },
      });
      if (error) throw new Error(error.message || "voice_one_reactive_reply_authorization_failed");
      return data as { ok: true; state: "armed"; max_replies: 1 };
    },
  });
}

export type AsaasConnectionCheckResult = {
  ok: boolean;
  provider: "asaas";
  status: number;
  checkedAt: string;
  externalEffects: false;
};

type AsaasConnectionErrorPayload = {
  error?: { code?: unknown; message?: unknown };
  provider?: unknown;
  status?: unknown;
};

async function explainAsaasConnectionError(error: unknown) {
  const context = (error as { context?: unknown } | null)?.context;
  if (!(context instanceof Response)) {
    return new Error("Não foi possível concluir a verificação protegida da Asaas.");
  }

  const payload = (await context
    .clone()
    .json()
    .catch(() => null)) as AsaasConnectionErrorPayload | null;
  if (payload?.provider === "asaas" && Number.isInteger(payload.status)) {
    return new Error(`A Asaas recusou a credencial produtiva (HTTP ${payload.status}).`);
  }

  const code = payload?.error?.code;
  const message = payload?.error?.message;
  if (
    typeof code === "string" &&
    [
      "finance_governance_required",
      "asaas_production_not_enabled",
      "asaas_credential_unavailable",
      "connection_check_rate_limited",
    ].includes(code) &&
    typeof message === "string"
  ) {
    return new Error(message);
  }

  return new Error("Não foi possível concluir a verificação protegida da Asaas.");
}

/**
 * Performs the narrow, server-side Asaas credential check. The browser never
 * receives the provider credential or account payload.
 */
export function useAsaasConnectionCheck(empresaId: string | null | undefined) {
  return useMutation({
    mutationFn: async () => {
      if (!empresaId) throw new Error("asaas_connection_empresa_required");
      const { data, error } = await supabase.functions.invoke<AsaasConnectionCheckResult>(
        "asaas-connection-check",
        { body: { empresa_id: empresaId } },
      );
      if (error) throw await explainAsaasConnectionError(error);
      return data;
    },
  });
}

/**
 * Read-only check of UAZAPI, Salvy, LSX or Resend. A provider refusal comes
 * back as HTTP 424 with the same result shape and is returned, not thrown.
 */
export function useIntegrationConnectionCheck(empresaId: string | null | undefined) {
  return useMutation({
    mutationFn: async (provider: IntegrationConnectionProvider) => {
      if (!empresaId) throw new Error("Selecione a empresa antes de verificar.");
      const { data, error } = await supabase.functions.invoke<IntegrationConnectionResult>(
        "integration-connection-check",
        { body: { empresa_id: empresaId, action: "check", provider } },
      );
      if (!error && isIntegrationConnectionResult(data, provider)) return data;
      const context = (error as { context?: unknown } | null)?.context;
      const payload =
        context instanceof Response
          ? await context
              .clone()
              .json()
              .catch(() => null)
          : null;
      if (isIntegrationConnectionResult(payload, provider)) return payload;
      const message = (payload as { error?: { code?: unknown; message?: unknown } } | null)?.error;
      if (typeof message?.message === "string" && typeof message.code === "string")
        throw new Error(message.message);
      throw new Error("Não foi possível concluir a verificação protegida.");
    },
  });
}

/** Timestamps of the last webhook/inbound event per integration (no payload). */
export function useIntegrationLastEvents(empresaId: string | null | undefined) {
  return useQuery({
    queryKey: ["eva-v11", "integration-last-events", empresaId],
    enabled: Boolean(empresaId),
    staleTime: 60_000,
    queryFn: async () => {
      const { data, error } = await supabase.functions.invoke<IntegrationLastEvents>(
        "integration-connection-check",
        { body: { empresa_id: empresaId, action: "last_events" } },
      );
      if (error || !data) throw new Error("Últimos eventos indisponíveis.");
      return data;
    },
  });
}

export type AsaasBalanceReadResult = {
  provider: "asaas";
  balanceCents: number;
  currency: "BRL";
  fetchedAt: string;
  externalEffects: false;
};

/** Explicit, user-triggered read of the current provider balance. */
export function useAsaasBalanceRead(empresaId: string | null | undefined) {
  return useMutation({
    mutationFn: async () => {
      if (!empresaId) throw new Error("asaas_balance_empresa_required");
      const { data, error } = await supabase.functions.invoke<AsaasBalanceReadResult>(
        "asaas-balance-read",
        { body: { empresa_id: empresaId } },
      );
      if (error) throw await explainAsaasConnectionError(error);
      return data;
    },
  });
}

export function useEvaOrchestraReadiness(empresaId: string | null | undefined) {
  return useQuery({
    queryKey: ["eva-product-configuration", empresaId, "orchestra"],
    enabled: Boolean(empresaId),
    staleTime: 30_000,
    retry: false,
    queryFn: () =>
      getEvaProductConfigurationSummary<EvaOrchestraReadinessSummary>(empresaId!, "orchestra"),
  });
}

export type TrustedPublicDataConfig = {
  provider_id: string;
  mode: "LIVE_READ" | "CACHE_ONLY" | "DISABLED" | "FIXTURE_ONLY";
  timeout_ms: number;
  max_retries: number;
  circuit_failure_threshold: number;
  circuit_cooldown_seconds: number;
  stale_cache_allowed: boolean;
  kill_switch_reason: string | null;
  updated_at?: string;
};

export function useTrustedPublicDataConfiguration(empresaId: string | null | undefined) {
  const query = useQuery({
    queryKey: ["eva-trusted-public-data-config", empresaId],
    enabled: Boolean(empresaId),
    retry: false,
    queryFn: async () => {
      const { data, error } = await supabase.functions.invoke<{ config: TrustedPublicDataConfig }>(
        "eva-public-data-config",
        { body: { empresa_id: empresaId, action: "read" } },
      );
      if (error) throw new Error(error.message || "trusted_public_data_config_read_failed");
      return data as { config: TrustedPublicDataConfig };
    },
  });
  const mutation = useMutation({
    mutationFn: async (config: Partial<TrustedPublicDataConfig>) => {
      const { data, error } = await supabase.functions.invoke<{ config: TrustedPublicDataConfig }>(
        "eva-public-data-config",
        { body: { empresa_id: empresaId, action: "update", config } },
      );
      if (error) throw new Error(error.message || "trusted_public_data_config_update_failed");
      return data as { config: TrustedPublicDataConfig };
    },
    onSuccess: () => void query.refetch(),
  });
  return { ...query, update: mutation };
}

export type FinanceScope = {
  empresaId: string;
  unidadeId?: string;
  periodStart?: string;
  periodEnd?: string;
};

export type FinanceApprovalStatus = "pending" | "approved" | "rejected" | "reversed";

export type FinanceCommandResult = {
  id: string;
  status: FinanceApprovalStatus;
  idempotent: boolean;
  subjectResultId?: string;
};

export type FinancePaymentResult = {
  id: string;
  status: string;
  reversed_at?: string | null;
};

export type SubmitInternalReceiptInput = {
  empresaId: string;
  installmentId: string;
  amountCents: number;
  paidAt: string;
  confirmationKey: string;
  reason: string;
  evidenceRef?: string;
};

export type ReviewFinancialApprovalInput = {
  approvalId: string;
  decision: "approved" | "rejected";
  reason: string;
};

export type SubmitFinanceExpenseInput = {
  empresaId: string;
  businessUnitId: string;
  description: string;
  supplierName: string;
  competenceDate: string;
  dueDate: string;
  amountCents: number;
  accountCode: string;
  costCenterId?: string;
  profitCenterId?: string;
  reason: string;
  idempotencyKey: string;
  evidenceRef?: string;
};

export type ReverseInternalPaymentInput = {
  paymentId: string;
  reason: string;
};

export type FinanceApprovalActionInput = {
  approvalId: string;
  decision: "approved" | "rejected";
  reason: string;
};

const rpc = createRpcCaller("eva_v11_rpc_failed");

export function callEvaV11ReadModel<T>(name: EvaV11ReadModelName, args: EvaV11RpcArgs) {
  return rpc<T>(name, args);
}

export function callEvaV11Command<T>(name: EvaV11CommandName, args: EvaV11RpcArgs) {
  return rpc<T>(name, args);
}

export type EvaFinanceWeeklyCalendarVersion = {
  year: number;
  version: number;
  jurisdictionCode: string;
  timezone: string;
  sourceReference: string;
};

export type EvaFinanceWeeklyCloseSchedule = {
  weekStart: string;
  weekEnd: string;
  submissionNominalDate: string;
  submissionEffectiveDate: string | null;
  validationNominalDate: string;
  validationEffectiveDate: string | null;
  lastWeeklyCycleOfMonth: boolean;
  fifthBusinessDay: string | null;
  finalCloseCutoffDate: string | null;
  calendarStatus: string;
  blockedReason: string | null;
  calendarVersions: EvaFinanceWeeklyCalendarVersion[];
};

export type EvaFinanceWeeklyCloseSubmission = {
  id: string;
  status: "submitted" | "validated";
  week_start: string;
  week_end: string;
  snapshot?: { receiptCount?: number; pendingBasisCount?: number };
};

export type EvaFinanceWeeklyCloseOverview = {
  schedule: EvaFinanceWeeklyCloseSchedule;
  submission: EvaFinanceWeeklyCloseSubmission | null;
  pendingBasis: Array<{
    sellerUserId?: string;
    employmentType?: string;
    revenueCents?: number;
    commissionableCents?: number;
    commissionCents?: number;
    status?: string;
  }>;
  receiptCount: number;
  pendingBasisCount: number;
  commissionProjectionCents: string;
  fixedSalaryCents: string;
  suspendedCommissionBasisCents: string;
  calendarVersions: EvaFinanceWeeklyCalendarVersion[];
  externalEffects: false;
};

export type EvaFinanceWeeklyCommissionTier = {
  tierNumber: number;
  lowerBoundCents: number;
  upperBoundCents: number | null;
  rateBps: number;
};

export const EVA_FINANCE_DEFAULT_PROGRESSIVE_TIERS: EvaFinanceWeeklyCommissionTier[] = [
  { tierNumber: 1, lowerBoundCents: 0, upperBoundCents: 500_000, rateBps: 0 },
  { tierNumber: 2, lowerBoundCents: 500_000, upperBoundCents: 1_000_000, rateBps: 7_000 },
  { tierNumber: 3, lowerBoundCents: 1_000_000, upperBoundCents: 2_000_000, rateBps: 8_000 },
  { tierNumber: 4, lowerBoundCents: 2_000_000, upperBoundCents: null, rateBps: 10_000 },
];

export type EvaFinanceWeeklyCompensationInput = {
  empresaId: string;
  businessUnitId: string;
  employmentType: "CLT" | "PJ" | "MEI";
  effectiveFrom: string;
  sourceReference: string;
  tiers: EvaFinanceWeeklyCommissionTier[];
  guaranteedFloorCents: number | null;
  guaranteedFloorPeriod: "week" | "month" | null;
  reason: string;
  idempotencyKey: string;
};

export function buildEvaFinanceWeeklyCompensationPayload(input: EvaFinanceWeeklyCompensationInput) {
  if (
    input.employmentType === "MEI" &&
    (input.guaranteedFloorCents === null ||
      !Number.isSafeInteger(input.guaranteedFloorCents) ||
      input.guaranteedFloorCents < 0 ||
      input.guaranteedFloorPeriod === null)
  ) {
    throw new Error("mei_floor_and_period_required");
  }
  if (
    input.employmentType !== "MEI" &&
    (input.guaranteedFloorCents !== null || input.guaranteedFloorPeriod !== null)
  ) {
    throw new Error("guaranteed_floor_only_for_mei");
  }
  return {
    p_empresa_id: input.empresaId,
    p_business_unit_id: input.businessUnitId,
    p_employment_type: input.employmentType,
    p_effective_from: input.effectiveFrom,
    p_source_reference: input.sourceReference,
    p_tiers: input.tiers,
    p_guaranteed_floor_cents: input.guaranteedFloorCents,
    p_guaranteed_floor_period: input.guaranteedFloorPeriod,
    p_reason: input.reason,
    p_idempotency_key: input.idempotencyKey,
  };
}

export function configureEvaFinanceWeeklyCompensation(input: EvaFinanceWeeklyCompensationInput) {
  return callEvaV11Command(
    "eva_finance_weekly_compensation_configure",
    buildEvaFinanceWeeklyCompensationPayload(input),
  );
}

export type EvaFinanceWeeklyCloseCommandResult = {
  submission: EvaFinanceWeeklyCloseSubmission;
  alreadySubmitted?: boolean;
  alreadyValidated?: boolean;
  externalEffects: false;
};

export type EvaFinanceBusinessCalendarPublishResult = {
  calendarVersionId: string;
  version: number;
  commandId: string;
  status: "published";
  alreadyPublished: boolean;
  externalEffects: false;
};

export function getEvaFinanceWeeklyCloseOverview(input: {
  empresaId: string;
  businessUnitId: string | null;
  weekStart: string;
}) {
  return rpc<unknown>("eva_finance_weekly_close_overview", {
    p_empresa_id: input.empresaId,
    p_business_unit_id: input.businessUnitId,
    p_week_start: input.weekStart,
  }).then(normalizeEvaFinanceWeeklyCloseOverview);
}

/**
 * The Fechamento page reads schedule.weekStart and the lists directly. A reply
 * without the schedule (empty, older backend) becomes a readable error instead
 * of a crashed page; missing lists become empty.
 */
export function normalizeEvaFinanceWeeklyCloseOverview(
  data: unknown,
): EvaFinanceWeeklyCloseOverview {
  const overview =
    data && typeof data === "object" && !Array.isArray(data)
      ? (data as Partial<EvaFinanceWeeklyCloseOverview>)
      : {};
  const schedule = overview.schedule;
  if (
    !schedule ||
    typeof schedule !== "object" ||
    typeof schedule.weekStart !== "string" ||
    typeof schedule.weekEnd !== "string"
  ) {
    throw new Error(
      "O cronograma da semana não está disponível agora. Tente de novo em instantes.",
    );
  }
  return {
    ...overview,
    schedule: {
      ...schedule,
      calendarVersions: Array.isArray(schedule.calendarVersions) ? schedule.calendarVersions : [],
    },
    submission: overview.submission ?? null,
    pendingBasis: Array.isArray(overview.pendingBasis) ? overview.pendingBasis : [],
    receiptCount: Number(overview.receiptCount ?? 0),
    pendingBasisCount: Number(overview.pendingBasisCount ?? 0),
    commissionProjectionCents: String(overview.commissionProjectionCents ?? "0"),
    fixedSalaryCents: String(overview.fixedSalaryCents ?? "0"),
    suspendedCommissionBasisCents: String(overview.suspendedCommissionBasisCents ?? "0"),
    calendarVersions: Array.isArray(overview.calendarVersions) ? overview.calendarVersions : [],
    externalEffects: false,
  };
}

export function submitEvaFinanceWeeklyClose(input: {
  empresaId: string;
  businessUnitId: string | null;
  weekStart: string;
  reason: string;
}) {
  return callEvaV11Command<EvaFinanceWeeklyCloseCommandResult>("eva_finance_weekly_close_submit", {
    p_empresa_id: input.empresaId,
    p_business_unit_id: input.businessUnitId,
    p_week_start: input.weekStart,
    p_reason: input.reason,
  });
}

export function validateEvaFinanceWeeklyClose(input: {
  empresaId: string;
  businessUnitId: string | null;
  weekStart: string;
  reason: string;
}) {
  return callEvaV11Command<EvaFinanceWeeklyCloseCommandResult>(
    "eva_finance_weekly_close_validate",
    {
      p_empresa_id: input.empresaId,
      p_business_unit_id: input.businessUnitId,
      p_week_start: input.weekStart,
      p_reason: input.reason,
    },
  );
}

export function publishEvaFinanceBusinessCalendar(input: {
  empresaId: string;
  businessUnitId: string | null;
  calendarYear: number;
  jurisdictionCode: string;
  timezoneName: string;
  sourceReference: string;
  holidays: Array<{ date: string; name: string }>;
  reason: string;
  idempotencyKey: string;
}) {
  return callEvaV11Command<EvaFinanceBusinessCalendarPublishResult>(
    "eva_finance_publish_business_calendar",
    {
      p_empresa_id: input.empresaId,
      p_business_unit_id: input.businessUnitId,
      p_calendar_year: input.calendarYear,
      p_jurisdiction_code: input.jurisdictionCode,
      p_timezone_name: input.timezoneName,
      p_source_reference: input.sourceReference,
      p_holidays: input.holidays,
      p_reason: input.reason,
      p_idempotency_key: input.idempotencyKey,
    },
  );
}

export function transitionEvaFinancePeriod(input: {
  empresaId: string;
  periodMonth: string;
  targetStatus: "SOFT_CLOSED" | "LOCKED" | "REOPENED";
  reason: string;
}) {
  return callEvaV11Command<unknown>("eva_finance_period_transition", {
    p_empresa_id: input.empresaId,
    p_period_month: input.periodMonth,
    p_target_status: input.targetStatus,
    p_reason: input.reason,
  });
}

export function submitInternalReceipt(input: SubmitInternalReceiptInput) {
  return callEvaV11Command<FinanceCommandResult>("eva_finance_submit_internal_receipt", {
    p_empresa_id: input.empresaId,
    p_installment_id: input.installmentId,
    p_amount_cents: input.amountCents,
    p_paid_at: input.paidAt,
    p_confirmation_key: input.confirmationKey,
    p_reason: input.reason,
    p_evidence_ref: input.evidenceRef ?? null,
  });
}

export function submitFinanceExpense(input: SubmitFinanceExpenseInput) {
  return callEvaV11Command<FinanceCommandResult>("eva_finance_submit_expense", {
    p_empresa_id: input.empresaId,
    p_business_unit_id: input.businessUnitId,
    p_description: input.description,
    p_supplier_name: input.supplierName,
    p_competence_date: input.competenceDate,
    p_due_date: input.dueDate,
    p_amount_cents: input.amountCents,
    p_account_code: input.accountCode,
    p_cost_center_id: input.costCenterId ?? null,
    p_profit_center_id: input.profitCenterId ?? null,
    p_reason: input.reason,
    p_idempotency_key: input.idempotencyKey,
    p_evidence_ref: input.evidenceRef ?? null,
  });
}

// Compatibility export for pages being moved from the legacy expense command.
export const createFinanceExpense = submitFinanceExpense;

export function reviewFinancialApproval(input: ReviewFinancialApprovalInput) {
  return callEvaV11Command<FinanceCommandResult>("eva_finance_review_financial_approval", {
    p_approval_id: input.approvalId,
    p_decision: input.decision,
    p_reason: input.reason,
  });
}

export function reverseInternalPayment(input: ReverseInternalPaymentInput) {
  return callEvaV11Command<FinancePaymentResult>("eva_finance_reverse_internal_payment", {
    p_payment_id: input.paymentId,
    p_reason: input.reason,
  });
}

export type FinanceOperationReadSection = "contratos" | "receber" | "pagar" | "aprovacoes";

export type FinanceOperationReadInput = {
  empresaId: string;
  section: FinanceOperationReadSection;
  periodStart: string;
  periodEnd: string;
};

export type FinanceOperationContract = {
  id: string;
  contract_number: string;
  status: string;
  gross_amount_cents: number;
  starts_at: string | null;
  ends_at: string | null;
  created_at: string;
};

export type FinanceOperationInstallment = {
  id: string;
  contract_id: string;
  installment_number: number;
  due_date: string;
  amount_cents: number;
  status: string;
};

export type FinanceOperationPayable = {
  id: string;
  description: string;
  supplier_name: string | null;
  due_date: string;
  amount_cents: number;
  status: string;
  approval_status: string | null;
};

export type FinanceOperationApproval = {
  id: string;
  kind: "receipt" | "expense" | "franchise_close";
  subject_id: string;
  status: string;
  reason: string | null;
  review_reason: string | null;
  created_at: string;
};

export type FinanceOperationReadResult = {
  contracts?: FinanceOperationContract[];
  installments?: FinanceOperationInstallment[];
  payables?: FinanceOperationPayable[];
  approvals?: FinanceOperationApproval[];
};

export type FinanceInternalPayment = {
  id: string;
};

type FinanceCompatibilityResult<T> = {
  data: T | null;
  error: { message?: string } | null;
};

type FinanceCompatibilityQuery<T> = PromiseLike<FinanceCompatibilityResult<T>> & {
  select(columns: string): FinanceCompatibilityQuery<T>;
  eq(column: string, value: unknown): FinanceCompatibilityQuery<T>;
  gte(column: string, value: unknown): FinanceCompatibilityQuery<T>;
  lt(column: string, value: unknown): FinanceCompatibilityQuery<T>;
  in(column: string, values: unknown[]): FinanceCompatibilityQuery<T>;
  is(column: string, value: unknown): FinanceCompatibilityQuery<T>;
  order(column: string, options: { ascending: boolean }): FinanceCompatibilityQuery<T>;
  limit(count: number): FinanceCompatibilityQuery<T>;
  maybeSingle(): FinanceCompatibilityQuery<T>;
};

type FinanceCompatibilityFrom = <T>(table: string) => FinanceCompatibilityQuery<T>;

function financeCompatibilityTable<T>(table: string) {
  const from = supabase.from.bind(supabase) as unknown as FinanceCompatibilityFrom;
  return from<T>(table);
}

async function executeFinanceCompatibilityQuery<T>(query: FinanceCompatibilityQuery<T>) {
  const { data, error } = await query;
  if (error) throw new Error(error.message || "eva_finance_read_failed");
  return data;
}

/**
 * Generated database types may lag the V11 finance schema. Keep the narrow,
 * read-only compatibility cast here so route components retain typed contracts.
 */
export async function readFinanceOperation(
  input: FinanceOperationReadInput,
): Promise<FinanceOperationReadResult> {
  if (input.section === "contratos") {
    const data = await executeFinanceCompatibilityQuery(
      financeCompatibilityTable<FinanceOperationContract[]>("eva_finance_contracts")
        .select("id, contract_number, status, gross_amount_cents, starts_at, ends_at, created_at")
        .eq("empresa_id", input.empresaId)
        .gte("created_at", `${input.periodStart}T00:00:00.000Z`)
        .lt("created_at", `${input.periodEnd}T00:00:00.000Z`)
        .order("created_at", { ascending: false })
        .limit(50),
    );
    return { contracts: data ?? [] };
  }

  if (input.section === "receber") {
    const data = await executeFinanceCompatibilityQuery(
      financeCompatibilityTable<FinanceOperationInstallment[]>("eva_finance_installments")
        .select("id, contract_id, installment_number, due_date, amount_cents, status")
        .eq("empresa_id", input.empresaId)
        .gte("due_date", input.periodStart)
        .lt("due_date", input.periodEnd)
        .order("due_date", { ascending: true })
        .limit(50),
    );
    return { installments: data ?? [] };
  }

  if (input.section === "pagar") {
    const data = await executeFinanceCompatibilityQuery(
      financeCompatibilityTable<FinanceOperationPayable[]>("eva_finance_payables")
        .select("id, description, supplier_name, due_date, amount_cents, status, approval_status")
        .eq("empresa_id", input.empresaId)
        .gte("due_date", input.periodStart)
        .lt("due_date", input.periodEnd)
        .order("due_date", { ascending: true })
        .limit(50),
    );
    return { payables: data ?? [] };
  }

  const data = await executeFinanceCompatibilityQuery(
    financeCompatibilityTable<FinanceOperationApproval[]>("eva_finance_approval_requests")
      .select("id, kind, subject_id, status, reason, review_reason, created_at")
      .eq("empresa_id", input.empresaId)
      .in("status", ["pending", "approved", "rejected"])
      .order("created_at", { ascending: false })
      .limit(50),
  );
  return { approvals: data ?? [] };
}

export type ReverseApprovedInternalReceiptInput = {
  approvalId: string;
  paymentId: string;
  reason: string;
};

type FinanceApprovalAuditEvent = {
  after_data: Record<string, unknown> | null;
};

/**
 * The approval audit is the backwards-safe request-to-payment mapping. Never
 * infer a payment from an installment: partial receipts make that ambiguous.
 */
export async function reverseApprovedInternalReceipt(input: ReverseApprovedInternalReceiptInput) {
  const auditEvents = await executeFinanceCompatibilityQuery(
    financeCompatibilityTable<FinanceApprovalAuditEvent[]>("eva_finance_audit_events")
      .select("after_data")
      .eq("event_type", "approval.approved")
      .eq("entity_type", "approval")
      .eq("entity_id", input.approvalId)
      .order("created_at", { ascending: false })
      .limit(2),
  );

  if (!auditEvents || auditEvents.length !== 1) {
    throw new Error("A aprovação não possui um vínculo de pagamento inequívoco para reversão.");
  }

  const linkedPaymentId = auditEvents[0].after_data?.subjectResultId;
  if (typeof linkedPaymentId !== "string" || linkedPaymentId !== input.paymentId) {
    throw new Error("O pagamento informado não corresponde à aprovação selecionada.");
  }

  const payments = await executeFinanceCompatibilityQuery(
    financeCompatibilityTable<FinanceInternalPayment[]>("eva_finance_payments")
      .select("id")
      .eq("id", input.paymentId)
      .eq("provider", "internal_eva")
      .eq("status", "confirmed")
      .limit(2),
  );
  if (!payments || payments.length !== 1) {
    throw new Error("O pagamento interno não está elegível para reversão.");
  }

  return reverseInternalPayment({ paymentId: input.paymentId, reason: input.reason });
}

export function useEvaV11ReadModel<T>(input: {
  name: EvaV11ReadModelName;
  args: EvaV11RpcArgs;
  enabled?: boolean;
  staleTime?: number;
  refetchInterval?: number | false;
  queryOptions?: Omit<UseQueryOptions<T>, "queryKey" | "queryFn">;
}) {
  return useQuery<T>({
    queryKey: ["eva-v11", input.name, input.args],
    enabled: input.enabled ?? true,
    staleTime: input.staleTime ?? 15_000,
    refetchInterval: input.refetchInterval ?? false,
    queryFn: () => callEvaV11ReadModel<T>(input.name, input.args),
    ...input.queryOptions,
  });
}
