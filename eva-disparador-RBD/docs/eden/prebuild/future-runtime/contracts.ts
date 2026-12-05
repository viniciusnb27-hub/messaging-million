// PREBUILD ONLY — not imported by runtime. Promote selectively after delta scan.

export type EvaPolicyTier =
  | "SAFETY"
  | "PRIVACY_LGPD"
  | "SECURITY_AUTHORIZATION"
  | "LEGAL_COMPLIANCE"
  | "BUSINESS_RULE"
  | "PRODUCT_RULE"
  | "BRAND"
  | "USER_EXPERIENCE"
  | "PERFORMANCE_COST_SPEED";

export type EvaPolicyOutcome = "ALLOW" | "DENY" | "REQUIRE_HUMAN" | "DEFER";

export interface EvaPolicyDecision {
  policyId: string;
  policyVersion: string;
  tier: EvaPolicyTier;
  outcome: EvaPolicyOutcome;
  reasonCode: string;
  correlationId: string;
  sourceId?: string;
  sourceVersion?: string;
  sourceEffectiveAt?: string;
}

export const EVA_POLICY_PRECEDENCE: readonly EvaPolicyTier[] = [
  "SAFETY",
  "PRIVACY_LGPD",
  "SECURITY_AUTHORIZATION",
  "LEGAL_COMPLIANCE",
  "BUSINESS_RULE",
  "PRODUCT_RULE",
  "BRAND",
  "USER_EXPERIENCE",
  "PERFORMANCE_COST_SPEED",
] as const;

export type EvaAgentStatus = "DRAFT" | "ACTIVE" | "SHADOW" | "DISABLED" | "RETIRED";
export type EvaCircuitState = "CLOSED" | "OPEN" | "HALF_OPEN";

export interface EvaAgentRegistryEntry {
  agentId: string;
  name: string;
  version: string;
  owner: string;
  model: string;
  mission: string;
  status: EvaAgentStatus;
  inputSchemaVersion: string;
  outputSchemaVersion: string;
  allowedTools: string[];
  requiredCapabilities: string[];
  fallbackAgentId?: string;
  humanFallbackRoute?: string;
  maxHops: number;
  maxAgentRetries: number;
  maxToolRetries: number;
  deadlineMs: number;
  reviewedAt?: string;
}

export interface EvaCircuitSnapshot {
  key: string;
  state: EvaCircuitState;
  failures: number;
  openedAt?: string;
  halfOpenAt?: string;
  reasonCode?: string;
}

export type RegistryLifecycle =
  | "DRAFT"
  | "REVIEW"
  | "APPROVED"
  | "DEPRECATED"
  | "EXPIRED"
  | "REVOKED";

export interface EvaKnowledgeRegistryEntry {
  sourceId: string;
  version: string;
  productId: string;
  empresaId?: string;
  owner: string;
  status: RegistryLifecycle;
  effectiveFrom: string;
  effectiveTo?: string;
  publishedAt?: string;
  expiresAt?: string;
  supersedes?: string;
  supersededBy?: string;
  contentHash: string;
  cacheKey: string;
}

export type EvaBrandAssetType =
  | "LOGO_PRIMARY"
  | "LOGO_MONO"
  | "ICON"
  | "PALETTE"
  | "FONT"
  | "SCREENSHOT_APPROVED"
  | "COPY_GUIDE";

export interface EvaBrandAsset extends EvaKnowledgeRegistryEntry {
  assetType: EvaBrandAssetType;
  assetId: string;
}

export interface LeadScoreSnapshot {
  leadId: string;
  score: number;
  scoreVersion: string;
  reasonCodes: string[];
  calculatedAt: string;
}

export const EVA_LOSS_REASONS = [
  "PRICE",
  "NO_RESPONSE",
  "NO_BUDGET",
  "TIMING",
  "COMPETITOR",
  "NO_FIT",
  "DUPLICATE",
  "LOST_CONTACT",
  "LEGAL",
  "TECHNICAL",
  "OTHER",
] as const;
export type EvaLossReason = (typeof EVA_LOSS_REASONS)[number];

export const EVA_CUSTOMER_LIFECYCLE = [
  "WON",
  "PAYMENT_CONFIRMED",
  "REGISTRATION_PENDING",
  "REGISTERED",
  "ACTIVATION_PENDING",
  "ACTIVE",
  "LOW_USAGE",
  "AT_RISK",
  "CANCEL_REQUESTED",
  "CANCELLED",
  "WINBACK_ELIGIBLE",
] as const;
export type EvaCustomerLifecycleState = (typeof EVA_CUSTOMER_LIFECYCLE)[number];

export type EvaCapacityState =
  | "NORMAL"
  | "WARNING"
  | "THROTTLE"
  | "STOP_RECOMMENDED"
  | "STOP_REQUIRED";

export interface EvaPartnerChannelBinding {
  partnerId: string;
  channelId: string;
  productId: string;
  empresaId: string;
  sellerId?: string;
  campaignId?: string;
  qrOrLinkAttribution?: string;
  approvedAssetId?: string;
  approvedOfferId?: string;
  commissionRuleId?: string;
  unitId?: string;
  validFrom: string;
  validTo?: string;
  status: "ACTIVE" | "DISABLED";
}

export type EvaIncidentSeverity = "SEV0" | "SEV1" | "SEV2" | "SEV3";
export interface EvaIncident {
  incidentId: string;
  severity: EvaIncidentSeverity;
  detectedAt: string;
  detectedBy: string;
  owner: string;
  productId?: string;
  empresaId?: string;
  effectId?: string;
  killSwitchUsed?: string;
  containment?: string;
  rootCause?: string;
  recovery?: string;
  postmortemStatus: "OPEN" | "DONE";
}

export interface EvaMcpToolPolicy {
  serverId: string;
  toolName: string;
  productId?: string;
  empresaId?: string;
  requiredCapabilities: string[];
  allowedAgentIds: string[];
  timeoutMs: number;
  maxRetries: number;
  piiMode: "DENY" | "MINIMIZE";
  enabled: boolean;
}
