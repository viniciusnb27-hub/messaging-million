export type MoneyCents = number;

export type EvaProductConfigurationReadinessBase = {
  generatedAt: string;
  posture: "read_only_fail_closed";
};

export type EvaIntegrationsReadinessSummary = EvaProductConfigurationReadinessBase & {
  governmentIntegrations?: import("@/lib/eva/integrations/government-integration-projection").GovernmentIntegrationsRuntime;
  salvy: {
    readModelAvailable: boolean;
    state: "disabled" | "fake_ready" | "unavailable";
    featureFlagEnabled: boolean;
    fakeHealthEnabled: boolean;
    providerClientEnabled: false;
    killSwitchEngaged: true;
    providerNetworkAllowed: false;
    externalEffectMode: string;
  };
  voice: {
    /** A configured secret is never treated as an operational receipt. */
    state: "disabled" | "waiting_for_receipt" | "operational";
    providerMode: "elevenlabs_central";
    providerModel: "scribe_v2";
    adapterImplemented: true;
    featureFlagEnabled: boolean;
    credentialConfigured: boolean;
    credentialValidated: boolean;
    providerNetworkAllowed: false;
    realTranscriptionAllowed: boolean;
    inboundPath: "disabled" | "governed_canary";
    canaryState: "unknown" | "unarmed" | "armed" | "consumed" | "expired";
    lastOutcome:
      | "unknown"
      | "none"
      | "captured"
      | "processing"
      | "succeeded"
      | "failed"
      | "skipped";
    /** Redacted receipt time; no audio, transcript, URL or provider secret. */
    lastOutcomeAt: string | null;
    maxBytes: number;
    allowedMimeTypes: string[];
    retentionApproved: false;
    legacyExternalPathObserved: false;
  };
};

export type EvaOrchestraReadinessSummary = EvaProductConfigurationReadinessBase & {
  orchestra: {
    mode: "not_implemented" | "shadow" | "fake";
    approvalState: "not_approved" | "approved";
    allowedCapabilities: string[];
    lastDecisionAt: string | null;
    externalToolsAllowed: false;
    networkAllowed: false;
    mcpRuntimeEnabled: false;
  };
};

export type EvaSellerWorkspaceSummary = {
  quota: {
    targetCents: MoneyCents;
    actualCents: MoneyCents;
    attainmentPercent: number;
  };
  queue: {
    assignedOpen: number;
    overdue: number;
    claimable?: number;
    oldestReadySeconds?: number | null;
  };
  pipeline: {
    openValue?: number;
    proposalCents?: MoneyCents;
    negotiationCents?: MoneyCents;
    forecastCents?: MoneyCents;
  };
  earnings: {
    entitlementCents?: MoneyCents;
    estimatedCents?: MoneyCents;
    earnedCents?: MoneyCents;
    closingCents?: MoneyCents;
    paidCents?: MoneyCents;
    payoutMode?: "payroll" | "managed_payout";
  };
};

export type EvaSellerActionQueueItem = {
  leadId: string;
  contactName: string;
  contactNumber: string | null;
  primaryEmail: string | null;
  conversationId: string | null;
  lifecycleStatus: string;
  value: number | null;
  stage: {
    id: string | null;
    name: string | null;
    color: string | null;
  };
  nextActionAt: string | null;
  overdue: boolean;
  updatedAt: string;
};

export type EvaSellerActionQueue = {
  counts: {
    assignedOpen: number;
    overdue: number;
    scheduled: number;
    unscheduled: number;
  };
  items: EvaSellerActionQueueItem[];
  generatedAt: string;
};

export type EvaSellerStageOption = {
  id: string;
  name: string;
  color: string;
  position: number;
};

export type EvaSellerStageOptions = {
  pipelineId: string;
  currentStageId: string;
  stages: EvaSellerStageOption[];
};

export type EvaSellerStageCommandResult = {
  leadId: string;
  contactName: string;
  previousStageId: string | null;
  previousStageName: string | null;
  stageId: string;
  stageName: string;
  changed: boolean;
  updatedAt: string;
};

export type EvaSellerLeadTimelineEvent = {
  id: string;
  source: string;
  action: string;
  metadata: Record<string, unknown>;
  actorUserId: string | null;
  createdAt: string;
};

export type EvaSellerLeadTimeline = {
  leadId: string;
  contactName: string;
  items: EvaSellerLeadTimelineEvent[];
  generatedAt: string;
};

export type EvaSellerFollowupCommandResult = {
  leadId: string;
  contactName: string;
  previousNextActionAt: string | null;
  nextActionAt: string | null;
  changed: boolean;
  updatedAt: string;
};

export type EvaSellerOpportunityValueCommandResult = {
  leadId: string;
  contactName: string;
  previousValue: number | null;
  value: number | null;
  changed: boolean;
  updatedAt: string;
};

export type EvaSellerActionUrgency = "overdue" | "due_soon" | "scheduled" | "unscheduled";

export function getSellerActionUrgency(
  nextActionAt: string | null,
  nowMs = Date.now(),
): EvaSellerActionUrgency {
  if (!nextActionAt) return "unscheduled";
  const actionMs = new Date(nextActionAt).getTime();
  if (!Number.isFinite(actionMs)) return "unscheduled";
  if (actionMs < nowMs) return "overdue";
  if (actionMs <= nowMs + 24 * 60 * 60 * 1000) return "due_soon";
  return "scheduled";
}

export type EvaSellerCommissionContract = {
  contractId: string;
  firstPaymentId: string;
  firstPaymentAt: string;
  productionCents: MoneyCents;
  sequence: number;
  cumulativeBeforeCents: MoneyCents;
  cumulativeAfterCents: MoneyCents;
  commissionableExcessCents: MoneyCents;
  entitlementCents: MoneyCents;
};

export type EvaSellerCommissionPreview = {
  empresaId: string;
  sellerUserId: string;
  periodMonth: string;
  planId: string;
  planVersion: number;
  productionMetric: string;
  totalProductionCents: MoneyCents;
  thresholdCents: MoneyCents;
  excessCents: MoneyCents;
  multiplierBps: number;
  maxMultiplierBps: number;
  totalEntitlementCents: MoneyCents;
  contracts: EvaSellerCommissionContract[];
};

export function getSellerCommissionPreviewProgress(
  preview: Pick<
    EvaSellerCommissionPreview,
    "totalProductionCents" | "thresholdCents" | "excessCents"
  >,
) {
  const productionCents = Math.max(preview.totalProductionCents, 0);
  const thresholdCents = Math.max(preview.thresholdCents, 0);

  return {
    thresholdProgressPercent:
      thresholdCents === 0 ? 100 : Math.min((productionCents * 100) / thresholdCents, 100),
    thresholdRemainingCents: Math.max(thresholdCents - productionCents, 0),
    commissionableStarted: preview.excessCents > 0,
  };
}

export type EvaManagementDre = {
  grossRevenueCents: MoneyCents;
  deductionsCents: MoneyCents;
  netRevenueCents: MoneyCents;
  directCostsCents: MoneyCents;
  contributionMarginCents: MoneyCents;
  operatingExpensesCents: MoneyCents;
  managementEbitdaCents: MoneyCents;
  financialResultCents: MoneyCents;
  managementResultCents: MoneyCents;
  dataQualityStatus?: "ok" | "attention";
  franchiseShareBasisStatus?: "pending_verified_nf_lsx_basis";
  periodStart?: string;
  periodEnd?: string;
  businessUnitId?: string | null;
};

export type EvaFranchiseFinanceSummary = {
  dre: EvaManagementDre;
  shareAccruedCents: null;
  sharePaidCents: null;
  franchiseShareBasisStatus: "pending_verified_nf_lsx_basis";
  cashBalanceCents?: MoneyCents;
  debtBalanceCents?: MoneyCents;
  runwayMonths?: number | null;
  overdueReceivablesCents?: MoneyCents;
};

export type EvaExecutiveBiUnit = {
  id: string;
  code?: string;
  name: string;
  unitType: string;
  consolidationMode?: "full" | "management_only" | "none";
  // Per-unit DRE on the corporate ledger, returned by eva_executive_bi_summary
  // since migration 20261019150000. Optional because a database that has not
  // applied that migration still returns units without these numbers.
  managementResultCents?: MoneyCents;
  contributionMarginCents?: MoneyCents;
  // Not produced by the read model yet.
  healthScore?: number | null;
};

export type EvaExecutiveBiSummary = {
  dre: EvaManagementDre;
  units: EvaExecutiveBiUnit[];
  calculatedAt?: string;
  sourceWatermark?: string | null;
  status?: "ok" | "stale" | "degraded";
};

// BI consolidado do C-Level (eva_clevel_bi_20261021). Receita da Yatta e volume que o
// cliente cobra na conta Asaas dele vêm sempre separados e nunca são somados.
export type EvaClevelBiMoney = {
  billedCents: number;
  receivedCents: number;
  openCents: number;
  overdueCents: number;
};

export type EvaClevelBiProduct = {
  productId: string | null;
  productCode: string;
  productName: string;
  yattaRevenue: EvaClevelBiMoney;
  customerVolume: EvaClevelBiMoney;
  activeContracts: number | null;
  newContracts: number | null;
  cancelledContracts: number | null;
  customers: number;
  usageQuantity: number | null;
  customerGmvCents: number | null;
};

export type EvaClevelBiByProduct = {
  periodStart: string;
  periodEnd: string;
  calculatedAt: string | null;
  products: EvaClevelBiProduct[];
};

export type EvaClevelBiCustomer = {
  productTenantId: string | null;
  displayName: string;
  clientEmpresaId: string | null;
  productCode: string | null;
  yattaRevenue: EvaClevelBiMoney;
  customerVolume: EvaClevelBiMoney;
  activeContracts: number | null;
  usageQuantity: number | null;
  customerGmvCents: number | null;
};

export type EvaClevelBiByCustomer = {
  periodStart: string;
  periodEnd: string;
  customers: EvaClevelBiCustomer[];
};
