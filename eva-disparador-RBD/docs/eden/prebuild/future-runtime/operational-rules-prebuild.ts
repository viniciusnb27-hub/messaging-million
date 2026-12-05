// PREBUILD ONLY — no runtime imports. Promote selectively after Terra reconciliation.

export type EvaMfaReadinessState = "DISABLED" | "READY_OPTIONAL" | "REQUIRED_BY_POLICY";

export interface EvaMfaReadiness {
  state: EvaMfaReadinessState;
  preserveCurrentSso: true;
  alterCurrentCallbacks: false;
  alterCurrentSessionFlow: false;
  allowedFactors: Array<"TOTP" | "WEBAUTHN">;
  requiredForCapabilities: string[];
  enabled: boolean;
}

export const EVA_MFA_DEFAULT: EvaMfaReadiness = {
  state: "DISABLED",
  preserveCurrentSso: true,
  alterCurrentCallbacks: false,
  alterCurrentSessionFlow: false,
  allowedFactors: ["TOTP", "WEBAUTHN"],
  requiredForCapabilities: [],
  enabled: false,
};

export interface EvaConversationAuditRequest {
  empresaId: string;
  productId: string;
  conversationId: string;
  transcriptId?: string;
  channel: "TEXT" | "VOICE_TRANSCRIPT";
  agentId: string;
  agentVersion: string;
  correlationId: string;
}

export interface EvaConversationAuditFinding {
  findingId: string;
  severity: "INFO" | "WARNING" | "REQUIRE_REVIEW" | "CRITICAL";
  reasonCodes: string[];
  policyIds: string[];
  sourceIds: string[];
  customerEffectAllowed: false;
}

export const EVA_CONVERSATION_AUDITOR_DEFAULT = {
  status: "SHADOW" as const,
  customerEffectAllowed: false as const,
  mayReadRawAudio: false as const,
  mayReadTenantScopedTranscript: true as const,
  mayTriggerCommercialAction: false as const,
  mayTriggerClinicalAction: false as const,
};

export type EvaCLevelNotificationSeverity = "INFO" | "ACTION" | "URGENT" | "CRITICAL";

export interface EvaCLevelNotification {
  notificationId: string;
  empresaId?: string;
  productId?: string;
  severity: EvaCLevelNotificationSeverity;
  reasonCode: string;
  title: string;
  body: string;
  correlationId: string;
  requiresHumanDecision: boolean;
  decisionPolicyId?: string;
  createdAt: string;
}

export const EVA_CLEVEL_NOTIFICATION_CHANNELS = {
  inApp: true,
  dedicatedExternalChannel: false,
  externalChannelRequiresSeparateGo: true,
} as const;

export type EvaWorkerRegime = "PJ_HOME_OFFICE" | "CLT";

export interface EvaClosingRule {
  regime: EvaWorkerRegime;
  cycle: "WEEKLY_MON_SUN" | "MONTHLY";
  closeRule: "MONDAY_AFTER_CYCLE" | "MONTH_END";
  paymentRule: "WEDNESDAY_AFTER_CLOSE" | "FIFTH_BUSINESS_DAY";
  version: string;
  effectiveFrom: string;
  effectiveTo?: string;
}

export const EVA_DEFAULT_CLOSING_RULES: EvaClosingRule[] = [
  {
    regime: "PJ_HOME_OFFICE",
    cycle: "WEEKLY_MON_SUN",
    closeRule: "MONDAY_AFTER_CYCLE",
    paymentRule: "WEDNESDAY_AFTER_CLOSE",
    version: "eden-2026-08-17",
    effectiveFrom: "2026-08-17",
  },
  {
    regime: "CLT",
    cycle: "MONTHLY",
    closeRule: "MONTH_END",
    paymentRule: "FIFTH_BUSINESS_DAY",
    version: "eden-2026-08-17",
    effectiveFrom: "2026-08-17",
  },
];

export function auditorCanCauseCustomerEffect(): false {
  return false;
}

export function dedicatedCLevelChannelEnabled(): false {
  return false;
}
