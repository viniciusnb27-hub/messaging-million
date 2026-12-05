export const SALES_AGENT_IDS = [
  "eva_orchestrator",
  "eva_outbound_acquisition",
  "eva_sales_b2c",
  "eva_sales_b2b",
  "eva_access_scheduling",
  "eva_compliance_handoff",
  "eva_sales_auditor_shadow",
  "legacy_sales_monolith_v1",
] as const;
export type SalesAgentId = (typeof SALES_AGENT_IDS)[number];
export const SALES_STATES = [
  "NEW",
  "ENGAGED",
  "SEGMENTED",
  "QUALIFIED",
  "RECOMMENDED",
  "OFFERED",
  "ACCEPTED",
  "CHECKOUT_OR_PROPOSAL_CREATED",
  "PAYMENT_PENDING",
  "PAID",
  "ACTIVATION_PENDING",
  "PAID_AND_ACTIVATED",
  "NURTURE",
  "HUMAN_REQUIRED",
  "OPT_OUT",
  "LOST_WITH_REASON",
  "TECHNICAL_BLOCK",
] as const;
export type SalesState = (typeof SALES_STATES)[number];
export const SALES_INTENTS = [
  "unknown",
  "outbound_reply",
  "b2c_purchase",
  "b2b_purchase",
  "price",
  "trial",
  "checkout",
  "payment_status",
  "activation",
  "existing_patient",
  "access",
  "scheduling",
  "human",
  "opt_out",
  "emergency",
  "privacy",
  "discount",
  "custom_contract",
  "integration",
  "clinical_detail",
] as const;
export type SalesIntent = (typeof SALES_INTENTS)[number];
export const SALES_TOOL_IDS = [
  "context.resolve",
  "policy.evaluate",
  "knowledge.offer.resolve",
  "crm.customer.read",
  "crm.opportunity.read",
  "crm.lead.upsert",
  "crm.opportunity.upsert",
  "crm.next_action.schedule",
  "sales.checkout.create",
  "sales.proposal.create",
  "sales.payment.status.read",
  "sales.trial.activate",
  "sales.activation.request",
  "clinic.patient.lookup",
  "clinic.account.create",
  "clinic.access.magic_link.create",
  "clinic.specialty.list",
  "clinic.availability.days.list",
  "clinic.availability.times.list",
  "clinic.appointment.create",
  "approval.discount.request",
  "consent.suppress",
  "handoff.request",
  "incident.create",
  "audit.trace.write",
  "audit.sales.grade",
] as const;
export type SalesToolId = (typeof SALES_TOOL_IDS)[number];
export type RuntimeMode = "off" | "shadow" | "fake";
export type EffectOutcome = "not_started" | "confirmed" | "rejected" | "unknown";
export interface SalesContextEnvelope {
  traceId: string;
  correlationId: string;
  mode: RuntimeMode;
  actorId: string | null;
  empresaId: string;
  tenantId: string | null;
  productId: string;
  channel: string;
  campaignId: string | null;
  consentState: "allowed" | "suppressed" | "unknown";
  customerRef: string | null;
  opportunityRef: string | null;
  customerKind: "unknown" | "b2c" | "b2b" | "existing_patient";
  currentAgentId: SalesAgentId | null;
  currentSalesState: SalesState;
  capabilities: readonly string[];
  enabledAgents: readonly SalesAgentId[];
  availableTools: readonly SalesToolId[];
  policyVersion: string;
  offerSnapshotRef: string | null;
}
export interface ToolRequest {
  toolId: SalesToolId;
  arguments: Record<string, unknown>;
  idempotencyKey: string | null;
  dryRun: boolean;
}
export interface ToolReceipt {
  toolId: SalesToolId;
  outcome: EffectOutcome;
  receiptRef: string | null;
  occurredAt: string;
  retryable: boolean;
  reasonCode: string;
}
export interface AgentDecision {
  agentId: SalesAgentId;
  agentVersion: string;
  intent: SalesIntent;
  confidence: number;
  customerMessage: string;
  salesState: SalesState;
  nextAgent: SalesAgentId | null;
  reasonCodes: readonly string[];
  sourceRefs: readonly string[];
  toolRequests: readonly ToolRequest[];
  requiresHuman: boolean;
  customerEffect: boolean;
}
export interface SalesAgentDefinition {
  id: SalesAgentId;
  purpose: string;
  customerFacing: boolean;
  allowedIntents: readonly SalesIntent[];
  allowedTools: readonly SalesToolId[];
  maxHops: number;
  fallbackAgent: SalesAgentId | null;
}
const COMMON_READ_TOOLS = [
  "context.resolve",
  "policy.evaluate",
  "knowledge.offer.resolve",
  "crm.customer.read",
  "crm.opportunity.read",
  "audit.trace.write",
] as const satisfies readonly SalesToolId[];
export const SALES_AGENT_CATALOG: readonly SalesAgentDefinition[] = [
  {
    id: "eva_orchestrator",
    purpose: "Resolve context, intent, policy, route and handoff.",
    customerFacing: false,
    allowedIntents: SALES_INTENTS,
    allowedTools: ["context.resolve", "policy.evaluate", "audit.trace.write"],
    maxHops: 4,
    fallbackAgent: "legacy_sales_monolith_v1",
  },
  {
    id: "eva_outbound_acquisition",
    purpose: "Handle consented first reply and segment to B2C or B2B.",
    customerFacing: true,
    allowedIntents: ["outbound_reply", "human", "opt_out", "privacy", "unknown"],
    allowedTools: [
      ...COMMON_READ_TOOLS,
      "crm.lead.upsert",
      "crm.next_action.schedule",
      "consent.suppress",
      "handoff.request",
    ],
    maxHops: 2,
    fallbackAgent: "eva_compliance_handoff",
  },
  {
    id: "eva_sales_b2c",
    purpose: "Own standard B2C sale through paid and activated.",
    customerFacing: true,
    allowedIntents: [
      "b2c_purchase",
      "price",
      "trial",
      "checkout",
      "payment_status",
      "activation",
      "human",
      "opt_out",
      "privacy",
      "unknown",
    ],
    allowedTools: [
      ...COMMON_READ_TOOLS,
      "crm.lead.upsert",
      "crm.opportunity.upsert",
      "crm.next_action.schedule",
      "sales.checkout.create",
      "sales.payment.status.read",
      "sales.trial.activate",
      "sales.activation.request",
      "consent.suppress",
      "handoff.request",
    ],
    maxHops: 3,
    fallbackAgent: "eva_compliance_handoff",
  },
  {
    id: "eva_sales_b2b",
    purpose: "Own standard B2B SPIN, proposal, checkout and onboarding.",
    customerFacing: true,
    allowedIntents: [
      "b2b_purchase",
      "price",
      "checkout",
      "payment_status",
      "activation",
      "discount",
      "custom_contract",
      "integration",
      "human",
      "opt_out",
      "privacy",
      "unknown",
    ],
    allowedTools: [
      ...COMMON_READ_TOOLS,
      "crm.lead.upsert",
      "crm.opportunity.upsert",
      "crm.next_action.schedule",
      "sales.checkout.create",
      "sales.proposal.create",
      "sales.payment.status.read",
      "sales.activation.request",
      "approval.discount.request",
      "consent.suppress",
      "handoff.request",
    ],
    maxHops: 3,
    fallbackAgent: "eva_compliance_handoff",
  },
  {
    id: "eva_access_scheduling",
    purpose: "Resolve existing patient access and scheduling safely.",
    customerFacing: true,
    allowedIntents: [
      "existing_patient",
      "access",
      "scheduling",
      "payment_status",
      "human",
      "emergency",
      "privacy",
      "clinical_detail",
    ],
    allowedTools: [
      "context.resolve",
      "policy.evaluate",
      "clinic.patient.lookup",
      "clinic.account.create",
      "clinic.access.magic_link.create",
      "clinic.specialty.list",
      "clinic.availability.days.list",
      "clinic.availability.times.list",
      "clinic.appointment.create",
      "handoff.request",
      "audit.trace.write",
    ],
    maxHops: 3,
    fallbackAgent: "eva_compliance_handoff",
  },
  {
    id: "eva_compliance_handoff",
    purpose: "Apply safety, privacy, opt-out, human and exception precedence.",
    customerFacing: true,
    allowedIntents: [
      "human",
      "opt_out",
      "emergency",
      "privacy",
      "discount",
      "custom_contract",
      "integration",
      "clinical_detail",
      "unknown",
    ],
    allowedTools: [
      "context.resolve",
      "policy.evaluate",
      "consent.suppress",
      "handoff.request",
      "incident.create",
      "audit.trace.write",
    ],
    maxHops: 1,
    fallbackAgent: null,
  },
  {
    id: "eva_sales_auditor_shadow",
    purpose: "Grade sales quality and risk with zero customer effect.",
    customerFacing: false,
    allowedIntents: SALES_INTENTS,
    allowedTools: ["policy.evaluate", "audit.sales.grade", "audit.trace.write"],
    maxHops: 0,
    fallbackAgent: null,
  },
  {
    id: "legacy_sales_monolith_v1",
    purpose: "Temporary explicit fallback and comparison baseline.",
    customerFacing: true,
    allowedIntents: SALES_INTENTS,
    allowedTools: ["audit.trace.write"],
    maxHops: 0,
    fallbackAgent: null,
  },
];
export type RouteInput = {
  intent: SalesIntent;
  customerKind: SalesContextEnvelope["customerKind"];
  inboundOrigin: "outbound" | "inbound" | "internal";
  currentAgentId: SalesAgentId | null;
  enabledAgents: readonly SalesAgentId[];
};
const isEnabled = (id: SalesAgentId, enabled: readonly SalesAgentId[]) => enabled.includes(id);
export function routeSalesIntent(input: RouteInput): SalesAgentId {
  const compliance: readonly SalesIntent[] = [
    "human",
    "opt_out",
    "emergency",
    "privacy",
    "clinical_detail",
  ];
  if (compliance.includes(input.intent) && isEnabled("eva_compliance_handoff", input.enabledAgents))
    return "eva_compliance_handoff";
  if (
    (input.customerKind === "existing_patient" ||
      ["existing_patient", "access", "scheduling"].includes(input.intent)) &&
    isEnabled("eva_access_scheduling", input.enabledAgents)
  )
    return "eva_access_scheduling";
  if (
    (input.customerKind === "b2b" ||
      ["b2b_purchase", "discount", "custom_contract", "integration"].includes(input.intent)) &&
    isEnabled("eva_sales_b2b", input.enabledAgents)
  )
    return "eva_sales_b2b";
  if (
    (input.customerKind === "b2c" ||
      ["b2c_purchase", "price", "trial", "checkout", "payment_status", "activation"].includes(
        input.intent,
      )) &&
    isEnabled("eva_sales_b2c", input.enabledAgents)
  )
    return "eva_sales_b2c";
  if (
    input.inboundOrigin === "outbound" &&
    input.intent === "outbound_reply" &&
    isEnabled("eva_outbound_acquisition", input.enabledAgents)
  )
    return "eva_outbound_acquisition";
  if (input.currentAgentId && isEnabled(input.currentAgentId, input.enabledAgents))
    return input.currentAgentId;
  if (isEnabled("eva_orchestrator", input.enabledAgents)) return "eva_orchestrator";
  return "legacy_sales_monolith_v1";
}
export const SALES_TRANSITIONS: Readonly<Record<SalesState, readonly SalesState[]>> = {
  NEW: ["ENGAGED", "OPT_OUT", "HUMAN_REQUIRED", "TECHNICAL_BLOCK"],
  ENGAGED: ["SEGMENTED", "NURTURE", "OPT_OUT", "HUMAN_REQUIRED", "LOST_WITH_REASON"],
  SEGMENTED: ["QUALIFIED", "NURTURE", "OPT_OUT", "HUMAN_REQUIRED", "LOST_WITH_REASON"],
  QUALIFIED: ["RECOMMENDED", "NURTURE", "HUMAN_REQUIRED", "LOST_WITH_REASON"],
  RECOMMENDED: ["OFFERED", "NURTURE", "HUMAN_REQUIRED", "LOST_WITH_REASON"],
  OFFERED: ["ACCEPTED", "NURTURE", "HUMAN_REQUIRED", "LOST_WITH_REASON"],
  ACCEPTED: ["CHECKOUT_OR_PROPOSAL_CREATED", "HUMAN_REQUIRED", "TECHNICAL_BLOCK"],
  CHECKOUT_OR_PROPOSAL_CREATED: ["PAYMENT_PENDING", "HUMAN_REQUIRED", "TECHNICAL_BLOCK"],
  PAYMENT_PENDING: ["PAID", "NURTURE", "HUMAN_REQUIRED", "TECHNICAL_BLOCK", "LOST_WITH_REASON"],
  PAID: ["ACTIVATION_PENDING", "HUMAN_REQUIRED", "TECHNICAL_BLOCK"],
  ACTIVATION_PENDING: ["PAID_AND_ACTIVATED", "HUMAN_REQUIRED", "TECHNICAL_BLOCK"],
  PAID_AND_ACTIVATED: [],
  NURTURE: ["ENGAGED", "SEGMENTED", "QUALIFIED", "OFFERED", "LOST_WITH_REASON", "OPT_OUT"],
  HUMAN_REQUIRED: [],
  OPT_OUT: [],
  LOST_WITH_REASON: [],
  TECHNICAL_BLOCK: ["ENGAGED", "HUMAN_REQUIRED", "LOST_WITH_REASON"],
};
export function transitionSalesState(from: SalesState, to: SalesState): SalesState {
  if (!SALES_TRANSITIONS[from].includes(to))
    throw new Error(`invalid_sales_transition:${from}->${to}`);
  return to;
}
export function assertToolAllowed(agentId: SalesAgentId, toolId: SalesToolId): void {
  const agent = SALES_AGENT_CATALOG.find((a) => a.id === agentId);
  if (!agent) throw new Error(`unknown_sales_agent:${agentId}`);
  if (!agent.allowedTools.includes(toolId))
    throw new Error(`sales_tool_denied:${agentId}:${toolId}`);
}
export function canRetryReceipt(receipt: ToolReceipt): boolean {
  return receipt.outcome !== "unknown" && receipt.retryable;
}
export const LEGACY_MARKER_ADAPTER: Readonly<
  Partial<Record<SalesToolId, { marker: string; legacyOnly: true }>>
> = {
  "clinic.specialty.list": { marker: "GET_SPECIALTIES", legacyOnly: true },
  "clinic.availability.days.list": { marker: "GET_DAYS", legacyOnly: true },
  "clinic.availability.times.list": { marker: "GET_TIMES", legacyOnly: true },
  "clinic.appointment.create": { marker: "CREATE_CONSULTATION", legacyOnly: true },
  "clinic.access.magic_link.create": { marker: "SEND_MAGIC_LINK", legacyOnly: true },
  "clinic.account.create": { marker: "CREATE_CLINIC_ACCOUNT", legacyOnly: true },
  "sales.trial.activate": { marker: "CREATE_TEST_ACCOUNT", legacyOnly: true },
  "handoff.request": { marker: "TRANSFER_LEAD", legacyOnly: true },
  "consent.suppress": { marker: "END_CONVERSATION", legacyOnly: true },
};
export function validateSalesAutonomyCatalog(): void {
  const ids = SALES_AGENT_CATALOG.map((a) => a.id);
  if (ids.length !== 8 || new Set(ids).size !== 8) throw new Error("sales_agent_catalog_invalid");
  const customerFacingActive = SALES_AGENT_CATALOG.filter(
    (a) => a.customerFacing && a.id !== "legacy_sales_monolith_v1",
  );
  if (!customerFacingActive.length) throw new Error("sales_customer_facing_agents_missing");
  const auditor = SALES_AGENT_CATALOG.find((a) => a.id === "eva_sales_auditor_shadow");
  if (!auditor || auditor.customerFacing) throw new Error("sales_auditor_customer_effect_invalid");
}
