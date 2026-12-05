export type BusinessDecisionOption = "A" | "B" | "C" | "D";

export interface BusinessDecisionResolution {
  question: number;
  option: BusinessDecisionOption;
  source: "USER_EXPLICIT" | "USER_FOLLOWED_RECOMMENDATION";
  rule?: string;
  guardrails?: readonly string[];
}

const EXPLICIT: Record<number, BusinessDecisionResolution> = {
  38: { question: 38, option: "B", source: "USER_EXPLICIT", rule: "nutrition_price_brl_49_90" },
  49: {
    question: 49,
    option: "B",
    source: "USER_EXPLICIT",
    rule: "phone_presence_is_commercially_sufficient_to_initiate_checkout_delivery",
    guardrails: [
      "applicable_legal_basis",
      "suppression_optout",
      "context_scope",
      "dispatch_gate",
      "audit_receipt",
    ],
  },
  71: {
    question: 71,
    option: "D",
    source: "USER_FOLLOWED_RECOMMENDATION",
    rule: "one_person_one_client_identity_patient_is_clinical_context_only",
  },
  85: {
    question: 85,
    option: "C",
    source: "USER_EXPLICIT",
    rule: "approved_new_agent_version_switches_100_percent_of_approved_scope_at_once",
    guardrails: ["required_tests_pass", "formal_approval", "immediate_rollback"],
  },
  91: {
    question: 91,
    option: "C",
    source: "USER_EXPLICIT",
    rule: "clevel_edit_creates_new_immutable_workflow_version",
  },
  99: {
    question: 99,
    option: "C",
    source: "USER_EXPLICIT",
    rule: "real_provider_available_when_authorized_but_off_is_absolute_kill_switch",
  },
  103: {
    question: 103,
    option: "C",
    source: "USER_EXPLICIT",
    rule: "first_real_campaign_canary_50_percent",
    guardrails: ["readiness_pass", "explicit_go", "p0_zero", "known_p1_zero"],
  },
  120: {
    question: 120,
    option: "B",
    source: "USER_EXPLICIT",
    rule: "recording_consent_may_be_presumed_only_where_legally_valid",
    guardrails: ["transparency", "legal_basis", "jurisdiction_channel_policy", "audit"],
  },
  178: {
    question: 178,
    option: "B",
    source: "USER_EXPLICIT",
    rule: "clevel_secret_management_without_plaintext_display",
  },
  191: {
    question: 191,
    option: "B",
    source: "USER_EXPLICIT",
    rule: "first_full_test_may_run_in_production_controlled_scope",
    guardrails: ["controlled_test_accounts", "controlled_scope", "external_effects_gated"],
  },
  194: {
    question: 194,
    option: "D",
    source: "USER_EXPLICIT",
    rule: "known_p1_must_be_corrected_before_advancing",
  },
  195: {
    question: 195,
    option: "B",
    source: "USER_EXPLICIT",
    rule: "first_real_use_all_approved_users",
    guardrails: [
      "ready_for_real_tests",
      "required_human_smoke",
      "p0_zero",
      "known_p1_zero",
      "effect_specific_go",
    ],
  },
};

/**
 * Canonical runtime resolution for the 200 C-Level business decisions.
 * The user explicitly chose to follow the written recommendation for every
 * remaining question. Recommendations are A except question 71, whose
 * recommendation is D. Explicit exceptions above always win.
 */
export function resolveBusinessDecision(question: number): BusinessDecisionResolution {
  if (!Number.isInteger(question) || question < 1 || question > 200) {
    throw new RangeError(
      `Business decision question must be between 1 and 200; received ${question}`,
    );
  }

  const explicit = EXPLICIT[question];
  if (explicit) return explicit;

  return {
    question,
    option: "A",
    source: question <= 20 ? "USER_EXPLICIT" : "USER_FOLLOWED_RECOMMENDATION",
  };
}

export const EVA_BUSINESS_DECISIONS = Object.freeze(
  Object.fromEntries(
    Array.from({ length: 200 }, (_, index) => {
      const decision = resolveBusinessDecision(index + 1);
      return [decision.question, decision];
    }),
  ) as Record<number, BusinessDecisionResolution>,
);

export const EVA_BUSINESS_RUNTIME_POLICY = Object.freeze({
  nutritionPriceBrl: 49.9,
  oneClientIdentity: true,
  patientIsClinicalContextOnly: true,
  agentApprovedSwitchPercent: 100,
  campaignFirstRealCanaryPercent: 50,
  transcriptRetentionYears: 5,
  rawAudioPersistedByEva: false,
  financeLedger: "finance_v11",
  providerOffIsRealEffectKillSwitch: true,
  firstFullTestMayRunInProduction: true,
  firstRealUseAllApprovedUsers: true,
  knownP1MustBeCorrectedBeforeAdvance: true,
  michaelAccountingTaxBase: "PENDING_FAIL_CLOSED",
  financing40000Terms: "PENDING_FAIL_CLOSED",
} as const);

export function mayAdvanceWithKnownSeverity(severity: "P0" | "P1" | "P2" | "P3"): boolean {
  return severity !== "P0" && severity !== "P1";
}

export function mayExecuteRealProviderEffect(
  providerEnabled: boolean,
  explicitGo: boolean,
): boolean {
  return providerEnabled && explicitGo;
}

export function mayPostPendingFinancialDefinition(
  definition: "michael_accounting_tax_base" | "financing_40000_terms",
): false {
  void definition;
  return false;
}
