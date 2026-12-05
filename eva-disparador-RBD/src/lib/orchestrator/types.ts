import { z } from "zod";

export const ORCHESTRATOR_MODES = ["off", "shadow", "fake"] as const;
export const OrchestratorModeSchema = z.enum(ORCHESTRATOR_MODES);
export type OrchestratorMode = z.infer<typeof OrchestratorModeSchema>;

export const INTENTS = [
  "information",
  "price",
  "plan",
  "psychology",
  "nutrition",
  "medical_care",
  "scheduling",
  "access",
  "trial",
  "standalone_consultation",
  "checkout",
  "open_invoice",
  "b2b",
  "institutional",
  "partner",
  "human",
  "opt_out",
  "emergency",
  "discount",
  "seller_onboarding",
  "brand",
  "campaign_execution",
  "sensitive_marketing",
  "identity_dedup",
  "nr1",
  "metric_query",
  "campaign_analysis",
  "clinical_detail",
  "unknown",
] as const;
export const IntentSchema = z.enum(INTENTS);
export type Intent = z.infer<typeof IntentSchema>;

export const SEGMENTS = [
  "b2c",
  "mei_personal",
  "mei_team",
  "small_business",
  "enterprise",
  "institutional",
  "partner",
  "existing_patient",
  "unknown",
] as const;
export const SegmentSchema = z.enum(SEGMENTS);
export type Segment = z.infer<typeof SegmentSchema>;

export const AGENT_IDS = [
  "eva_reception_router",
  "eva_b2c_sales",
  "eva_b2b_sales",
  "eva_access_scheduling",
  "eva_compliance_handoff",
  "legacy_specialist",
] as const;
export const AgentIdSchema = z.enum(AGENT_IDS);
export type AgentId = z.infer<typeof AgentIdSchema>;

export const CONVERSATION_STATES = [
  "NEW",
  "IDENTIFIED",
  "SEGMENTED",
  "QUALIFYING",
  "OFFER_PRESENTED",
  "ACTION_PENDING",
  "HANDOFF_REQUESTED",
  "HANDOFF_QUEUED",
  "ONBOARDING",
  "ACTIVE",
  "RETENTION",
  "CLOSED",
  "SUPPRESSED",
] as const;
export const ConversationStateSchema = z.enum(CONVERSATION_STATES);
export type ConversationState = z.infer<typeof ConversationStateSchema>;

export const RISK_CODES = [
  "EMERGENCY",
  "SENSITIVE_HEALTH_DATA",
  "OPT_OUT",
  "HUMAN_REQUEST",
  "CLINICAL_SCOPE",
  "PRICE_SOURCE_MISSING",
  "PRICE_SOURCE_EXPIRED",
  "PRICE_SOURCE_CONFLICT",
  "SOURCE_SCOPE_MISMATCH",
  "WHITE_LABEL",
  "DISCOUNT_APPROVAL",
  "FINANCE_FLAG_CHANGE",
  "SENSITIVE_MARKETING",
  "CAMPAIGN_GOVERNANCE",
  "TOOL_PERMISSION",
  "TOOL_UNAVAILABLE",
  "LOW_CONFIDENCE",
  "LOOP",
  "HOP_LIMIT",
  "SHADOW_WRITE_ATTEMPT",
  "IDEMPOTENCY_CONFLICT",
  "HUMAN_TAKEOVER",
] as const;
export const RiskCodeSchema = z.enum(RISK_CODES);
export type RiskCode = z.infer<typeof RiskCodeSchema>;

export const REASON_CODES = [
  "POSITIONING_QUERY",
  "PRICE_REQUIRES_SOURCE",
  "SOURCE_APPROVED",
  "SOURCE_MISSING",
  "SOURCE_EXPIRED",
  "SOURCE_CONFLICT_RECORDED",
  "SOURCE_SCOPE_MISMATCH",
  "B2C_DETECTED",
  "B2B_DETECTED",
  "B2B_ENTERPRISE_DETECTED",
  "INSTITUTIONAL_DETECTED",
  "PARTNER_DETECTED",
  "MEI_PERSONAL_DETECTED",
  "MEI_TEAM_DETECTED",
  "HUMAN_REQUESTED",
  "OPT_OUT_REQUESTED",
  "EMERGENCY_DETECTED",
  "CLINICAL_SCOPE_RESTRICTED",
  "SENSITIVE_MEDIA_BLOCKED",
  "CAMPAIGN_REQUIRES_GOVERNANCE",
  "DISCOUNT_REQUIRES_SUPERVISION",
  "SELLER_REQUIRES_SUPERVISION",
  "FINANCE_FLAGS_PROTECTED",
  "WHITE_LABEL_REJECTED",
  "IDENTITY_REUSE_REQUIRED",
  "POLICY_BLOCKED",
  "POLICY_PRECEDENCE_APPLIED",
  "TOOL_ALLOWLIST_APPLIED",
  "TOOL_UNAVAILABLE_RETRYABLE",
  "SHADOW_NO_WRITE",
  "FAKE_ONLY",
  "LOW_CONFIDENCE_CLARIFICATION",
  "LOOP_PREVENTED",
  "HOP_LIMIT_REACHED",
  "LEGACY_BYPASS",
  "NORTH_STAR_NOT_MET",
  "METRIC_NOT_AVAILABLE",
  "TRIAL_OFFER_REQUIRED",
  "TRIAL_LIMIT_REACHED",
  "STANDALONE_PREPAYMENT_REQUIRED",
  "CHECKOUT_GOVERNANCE_REQUIRED",
  "HUMAN_CONTROL_ACTIVE",
] as const;
export const ReasonCodeSchema = z.enum(REASON_CODES);
export type ReasonCode = z.infer<typeof ReasonCodeSchema>;

export const TOOL_NAMES = [
  "knowledge.source.read.fake",
  "knowledge.price.read.fake",
  "identity.lookup.fake",
  "crm.lead.upsert.fake",
  "crm.opportunity.create.fake",
  "consent.suppress.fake",
  "handoff.request.fake",
  "clinic.catalog.read.fake",
  "finance.open_invoice.read.fake",
  "clinic.appointment.create.fake",
  "sales.trial.activate.fake",
  "sales.checkout.create.fake",
  "supervision.approval.request.fake",
  "incident.create.fake",
  "trace.write.fake",
] as const;
export const ToolNameSchema = z.enum(TOOL_NAMES);
export type ToolName = z.infer<typeof ToolNameSchema>;

export const SOURCE_STATUSES = ["approved", "review", "obsolete", "archived", "missing"] as const;
export const SourceStatusSchema = z.enum(SOURCE_STATUSES);
export type SourceStatus = z.infer<typeof SourceStatusSchema>;

export const ACTIONS = ["respond", "clarify", "handoff", "block", "bypass"] as const;
export const OrchestrationActionSchema = z.enum(ACTIONS);
export type OrchestrationAction = z.infer<typeof OrchestrationActionSchema>;

export const ToolRiskSchema = z.enum(["read", "write", "sensitive"]);
export type ToolRisk = z.infer<typeof ToolRiskSchema>;

export const SourceReferenceSchema = z
  .object({
    sourceId: z.string().min(1),
    version: z.string().min(1),
    status: SourceStatusSchema,
    validFrom: z.string().min(1),
    validTo: z.string().nullable().default(null),
    scope: z.array(SegmentSchema).default([]),
  })
  .strict();
export type SourceReference = z.infer<typeof SourceReferenceSchema>;

export const OrchestratorInputSchema = z
  .object({
    message: z.string().trim().min(1).max(10000),
    mode: OrchestratorModeSchema.default("off"),
    tenantId: z.string().min(1).max(128),
    conversationId: z.string().min(1).max(128),
    channel: z.enum(["whatsapp", "web", "email", "internal", "test"]).default("test"),
    source: z
      .object({
        kind: z.string().min(1).max(80).default("unknown"),
        campaignId: z.string().max(128).optional(),
        partnerId: z.string().max(128).optional(),
        sellerId: z.string().max(128).optional(),
      })
      .default({ kind: "unknown" }),
    consent: z
      .object({
        status: z.enum(["granted", "missing", "revoked", "not_required"]).default("missing"),
        channel: z.string().max(40).optional(),
        purpose: z.string().max(120).optional(),
      })
      .default({ status: "missing" }),
    conversation: z
      .object({
        state: ConversationStateSchema.default("NEW"),
        // This is a read-only projection of the existing conversation/handoff
        // authority. The shadow router never changes control ownership.
        controlMode: z.enum(["AI", "HUMAN"]).default("AI"),
        // Only the governed human-return command may set this evidence-backed
        // observation. A caller cannot regain AI control by sending text alone.
        humanReturnAccepted: z.boolean().default(false),
        humanReturnEvidenceId: z.string().min(1).max(128).optional(),
        currentAgent: AgentIdSchema.optional(),
        visitedAgents: z.array(AgentIdSchema).default([]),
        hopCount: z.number().int().min(0).max(100).default(0),
        segment: SegmentSchema.optional(),
      })
      .default({
        state: "NEW",
        controlMode: "AI",
        humanReturnAccepted: false,
        visitedAgents: [],
        hopCount: 0,
      }),
    metadata: z.record(z.string(), z.unknown()).default({}),
    now: z.string().datetime().optional(),
  })
  .strict();
export type OrchestratorInput = z.infer<typeof OrchestratorInputSchema>;

export const ClassificationSchema = z
  .object({
    intent: IntentSchema,
    segment: SegmentSchema,
    confidence: z.number().min(0).max(1),
    riskCodes: z.array(RiskCodeSchema),
    reasonCodes: z.array(ReasonCodeSchema),
  })
  .strict();
export type Classification = z.infer<typeof ClassificationSchema>;

export const AgentDefinitionSchema = z
  .object({
    id: AgentIdSchema,
    name: z.string().min(1),
    version: z.string().min(1),
    owner: z.enum(["Sol", "Terra", "Luna"]),
    active: z.boolean(),
    mission: z.string().min(1),
    allowedIntents: z.array(IntentSchema),
    allowedTools: z.array(ToolNameSchema),
    excludedCapabilities: z.array(z.string()),
    fallbackAgent: AgentIdSchema.optional(),
    maxHops: z.number().int().min(0).max(5).default(3),
  })
  .strict();
export type AgentDefinition = z.infer<typeof AgentDefinitionSchema>;

export const OrchestrationDecisionSchema = z
  .object({
    traceId: z.string().min(1),
    mode: OrchestratorModeSchema,
    intent: IntentSchema,
    segment: SegmentSchema,
    selectedAgent: AgentIdSchema,
    action: OrchestrationActionSchema,
    terminal: z.boolean(),
    confidence: z.number().min(0).max(1),
    riskCodes: z.array(RiskCodeSchema),
    reasonCodes: z.array(ReasonCodeSchema),
    policiesApplied: z.array(z.string()),
    allowedTools: z.array(ToolNameSchema),
    requestedTools: z.array(ToolNameSchema),
    sourceRefs: z.array(SourceReferenceSchema),
    nextState: ConversationStateSchema,
    requiredApproval: z.string().nullable(),
  })
  .strict();
export type OrchestrationDecision = z.infer<typeof OrchestrationDecisionSchema>;

export const ToolActionRequestSchema = z
  .object({
    id: z.string().min(1),
    tool: ToolNameSchema,
    risk: ToolRiskSchema,
    input: z.record(z.string(), z.unknown()),
    idempotencyKey: z.string().min(1),
    confirmed: z.boolean().default(false),
  })
  .strict();
export type ToolActionRequest = z.infer<typeof ToolActionRequestSchema>;

export const SpecialistResponseSchema = z
  .object({
    responseText: z.string().min(1),
    nextState: ConversationStateSchema,
    factsUsed: z.array(SourceReferenceSchema),
    requestedActions: z.array(ToolActionRequestSchema),
    confidence: z.number().min(0).max(1),
  })
  .strict();
export type SpecialistResponse = z.infer<typeof SpecialistResponseSchema>;

export const ToolBrokerResultSchema = z
  .object({
    requestId: z.string().min(1),
    tool: ToolNameSchema,
    status: z.enum(["simulated", "skipped", "failed", "blocked", "replayed"]),
    output: z.record(z.string(), z.unknown()).default({}),
    retryable: z.boolean().default(false),
    errorCode: z.string().nullable().default(null),
  })
  .strict();
export type ToolBrokerResult = z.infer<typeof ToolBrokerResultSchema>;

export const TraceEventSchema = z
  .object({
    at: z.string().min(1),
    type: z.string().min(1),
    agentId: AgentIdSchema.optional(),
    policyId: z.string().optional(),
    tool: ToolNameSchema.optional(),
    status: z.string().optional(),
    details: z.record(z.string(), z.unknown()).default({}),
  })
  .strict();
export type TraceEvent = z.infer<typeof TraceEventSchema>;

export const OrchestratorTraceSchema = z
  .object({
    traceId: z.string().min(1),
    conversationId: z.string().min(1),
    tenantId: z.string().min(1),
    mode: OrchestratorModeSchema,
    startedAt: z.string().min(1),
    completedAt: z.string().nullable(),
    events: z.array(TraceEventSchema),
  })
  .strict();
export type OrchestratorTrace = z.infer<typeof OrchestratorTraceSchema>;

export const OrchestratorResultSchema = z
  .object({
    bypassLegacy: z.boolean(),
    decision: OrchestrationDecisionSchema,
    response: SpecialistResponseSchema,
    toolResults: z.array(ToolBrokerResultSchema),
    trace: OrchestratorTraceSchema,
  })
  .strict();
export type OrchestratorResult = z.infer<typeof OrchestratorResultSchema>;

export type KnowledgeSource = SourceReference & {
  catalogId: string;
  title: string;
  data: Record<string, unknown>;
};
export type PolicyEvaluation = {
  action?: OrchestrationAction;
  agent?: AgentId;
  terminal?: boolean;
  nextState?: ConversationState;
  riskCodes: RiskCode[];
  reasonCodes: ReasonCode[];
  policiesApplied: string[];
  requestedTools: ToolName[];
  sourceRefs: SourceReference[];
  requiredApproval?: string | null;
};
