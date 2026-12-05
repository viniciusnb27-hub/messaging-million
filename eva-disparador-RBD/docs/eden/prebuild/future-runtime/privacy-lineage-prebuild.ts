// PREBUILD ONLY — not imported by runtime. Reconcile with canonical CRM/orchestrator/privacy modules before promotion.

export const EVA_MEDIA_ALLOWED_FIELDS = [
  "campaign_id",
  "source",
  "utm_source",
  "utm_medium",
  "utm_campaign",
  "product_id",
  "segment",
  "conversion_event",
] as const;

export type EvaMediaAllowedField = (typeof EVA_MEDIA_ALLOWED_FIELDS)[number];

export interface EvaPrivacySafeHandoff {
  correlationId: string;
  empresaId: string;
  productId?: string;
  reasonCode: string;
  summary: string;
  includedFields: string[];
  excludedSensitiveClasses: string[];
}

export interface EvaDecisionLineage {
  correlationId: string;
  requestId: string;
  conversationId?: string;
  agentId: string;
  agentVersion: string;
  policyId?: string;
  policyVersion?: string;
  sourceId?: string;
  sourceVersion?: string;
  sourceEffectiveAt?: string;
  toolName?: string;
  toolResultClass?: "SUCCESS" | "DENIED" | "FAILED" | "UNKNOWN";
  reasonCode: string;
  outcome: "ALLOW" | "DENY" | "REQUIRE_HUMAN" | "DEFER";
  fallbackAgentId?: string;
  humanHandoffRoute?: string;
}

export interface EvaSellerAttributionEvent {
  leadId: string;
  opportunityId?: string;
  empresaId: string;
  productId?: string;
  sellerId?: string;
  campaignId?: string;
  source?: string;
  utmSource?: string;
  utmMedium?: string;
  utmCampaign?: string;
  occurredAt: string;
}

export function assertMediaPayloadAllowlist(payload: Record<string, unknown>): void {
  const allowed = new Set<string>(EVA_MEDIA_ALLOWED_FIELDS);
  const unknown = Object.keys(payload).filter((key) => !allowed.has(key));
  if (unknown.length > 0)
    throw new Error(`MEDIA_PAYLOAD_DENY_UNKNOWN_FIELDS:${unknown.sort().join(",")}`);
}

export function healthDataAllowedForCommercialAudience(): false {
  return false;
}
