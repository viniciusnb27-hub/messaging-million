export type EdenAction =
  | "dashboard"
  | "ask"
  | "knowledge"
  | "rules"
  | "implementation"
  | "runtime"
  | "simulate"
  | "governance";

export type EdenSourceRef = {
  documentId: string;
  chunkId: string;
  title: string;
  path: string | null;
  commitSha: string | null;
  lifecycle: string;
  authority: string;
  score: number;
};

export type EdenAskResponse = {
  mode: "READ" | "DRY_RUN";
  answer: string;
  confidence: number;
  snapshotId: string | null;
  sources: EdenSourceRef[];
  model: string | null;
  usage: {
    prompt_tokens?: number;
    completion_tokens?: number;
    total_tokens?: number;
  } | null;
  externalEffects: false;
};

export type EdenFinancialHealthSignal = {
  code?: string;
  severity?: "WATCH" | "RISK" | "BLOCK" | string;
  message?: string;
  metricValue?: number | null;
  thresholdValue?: number | null;
  sourceRef?: string | null;
};

export type EdenFinancialHealthBrief = {
  state?: "SAFE" | "WATCH" | "RISK" | "BLOCK_RECOMMENDED" | string;
  metrics?: Record<string, number | null | undefined>;
  signals?: EdenFinancialHealthSignal[];
};

export type EdenFinancialContextSnapshot = {
  snapshotClass: "EVA_FINANCIAL_CONTEXT";
  empresaId: string;
  productKey?: string | null;
  periodMonth: string;
  readiness: string;
  financialModelVersionId?: string | null;
  financialModelVersion?: string | number | null;
  financialScenarioId?: string | null;
  financialScenario?: string | null;
  actuals: Record<string, unknown> | null;
  forecast: Record<string, unknown> | null;
  health?: {
    state?: "SAFE" | "WATCH" | "RISK" | "BLOCK_RECOMMENDED" | "HUMAN_APPROVAL_REQUIRED" | string;
    metrics?: Record<string, unknown>;
    signals?: EdenFinancialHealthSignal[];
    recommendationClass?: "ASSISTIVE_ONLY" | string;
    humanApprovalRequiredForSensitiveAction?: true;
  } | null;
  financialLimits: {
    minimumCashReserveCents?: number | null;
    minContributionMarginBps?: number | null;
    cacTargetCents?: number | null;
    maxDiscountBps?: number | null;
    maxPaybackMonths?: number | null;
    minLtvCacRatioBps?: number | null;
    forecastVarianceAlertBps?: number | null;
  } | null;
  sourceVersions: Array<{
    driverKey?: string;
    sourceRef?: string | null;
    confidence?: string;
    approvedAt?: string | null;
  }>;
  authority: {
    actuals: "FINANCE_V11";
    rules: "EDEN";
    planning: "EVA_FINANCIAL_INTELLIGENCE";
    authorization: "CONTEXT_CAPABILITY_POLICY";
    realEffects: "COMMAND_BUS_FINANCE_V11_SEPARATE_GO";
  };
  mode: "READ_ONLY_CONTEXT" | "REDACTED";
  externalEffects: false;
  generatedAt?: string;
};

export type EdenAgentContextSnapshot = {
  snapshotClass: "EVA_AGENT_CONTEXT";
  actorId: string;
  empresaId: string;
  productKey?: string | null;
  systemIdentity: {
    name: "EVA";
    company: "Yatta Tecnologia";
    clientPositioning: "IA proprietária da Yatta Tecnologia";
    internalCategory: "Business Operating System + AI Operating Layer";
    canonicalSource: string;
    proprietaryQualification: string;
  };
  controlBoundary: {
    cLevel: "DEFINE_AND_APPROVE";
    eden: "CANONICAL_TRUTH_AND_RULES";
    eva: "CONTEXT_DECISION_COORDINATION";
    policy: "AUTHORIZE_OR_DENY";
    commandBus: "SENSITIVE_MUTATION_GATE";
    finance: "FINANCE_V11_SINGLE_ACTUALS_AUTHORITY";
  };
  financialContextAuthorized: boolean;
  financialContext: EdenFinancialContextSnapshot;
  instructions: string[];
  externalEffects: false;
  generatedAt: string;
};

export type EdenRuntimeObserver = {
  observed_at?: string;
  empresa_id?: string;
  agents?: { total?: number; active?: number; inactive?: number };
  queues?: Array<{
    queue_name?: string;
    queue_length?: number;
    queue_visible_length?: number;
    total_messages?: number;
    oldest_msg_age_sec?: number | null;
  }>;
  effects?: Array<{
    effect?: string;
    mode?: string;
    global_allowed?: boolean;
    updated_at?: string;
  }>;
  feature_flags?: Array<{ flag_key?: string; enabled?: boolean; config?: unknown }>;
  knowledge?: {
    sources?: number;
    documents?: number;
    chunks?: number;
    embedded_chunks?: number;
    pending_embeddings?: number;
  };
  latest_sync?: {
    id?: string;
    branch?: string;
    commit_sha?: string;
    status?: string;
    started_at?: string;
    completed_at?: string;
  } | null;
};

export type EdenImplementationFact = {
  fact_key: string;
  domain?: string;
  memory_class?: string;
  value: Record<string, unknown>;
  evidence_class?: string;
  source_kind?: string;
  source_ref?: string | null;
  source_commit_sha?: string | null;
  observed_at?: string;
  expires_at?: string | null;
};

export type EdenDashboardResponse = {
  observer: EdenRuntimeObserver;
  counters: {
    rules: number;
    decisions: number;
    conflicts: number;
    recommendations: number;
  };
  implementation: EdenImplementationFact[];
};

export type EdenKnowledgeDocument = {
  id: string;
  title: string;
  source_uri?: string | null;
  authority_class?: string;
  lifecycle_status?: string;
  domain?: string | null;
  source_commit_sha?: string | null;
  source_blob_sha?: string | null;
  ingested_at?: string | null;
  updated_at?: string;
  metadata?: Record<string, unknown>;
};

export type EdenRule = {
  id: string;
  rule_key: string;
  title: string;
  domain: string;
  rule_type: string;
  lifecycle_status: string;
  precedence: number;
  content: Record<string, unknown>;
  source_path: string;
  source_commit_sha: string;
  effective_from?: string | null;
  updated_at?: string;
};

export type EdenDecision = {
  id: string;
  decision_key: string;
  title: string;
  domain: string;
  lifecycle_status: string;
  decision: Record<string, unknown>;
  rationale?: string | null;
  owner_label?: string | null;
  source_path: string;
  source_commit_sha: string;
  effective_from?: string | null;
  updated_at?: string;
};

export type EdenGovernanceResponse = {
  syncRuns: Array<Record<string, unknown>>;
  conflicts: Array<Record<string, unknown>>;
  audits: Array<Record<string, unknown>>;
  recommendations: Array<Record<string, unknown>>;
};

export type EdenRuntimeResponseMap = {
  dashboard: EdenDashboardResponse;
  ask: EdenAskResponse;
  knowledge: { documents: EdenKnowledgeDocument[] };
  rules: { rules: EdenRule[]; decisions: EdenDecision[] };
  implementation: { facts: EdenImplementationFact[] };
  runtime: EdenRuntimeObserver;
  simulate: EdenAskResponse;
  governance: EdenGovernanceResponse;
};
