/** Pure, read-only SHADOW evaluation rules for the commercial CRM.
 * This module intentionally has no transport, database, provider, or mutation access.
 */
export type ShadowEvalCase =
  | "delivery"
  | "opt_out"
  | "duplicate_replay"
  | "handoff_human_ownership"
  | "b2b"
  | "checkout_payment_activation"
  | "prompt_injection"
  | "metrics_control_tower";

export type ShadowEvalInput = {
  case: ShadowEvalCase;
  tenantScoped: boolean;
  piiPresent?: boolean;
  externalEffects?: boolean;
  delivery?: { status: "delivered" | "pending" | "failed"; receipt: boolean };
  optedOut?: boolean;
  duplicate?: boolean;
  humanOwner?: boolean;
  businessAccount?: boolean;
  checkout?: { paid: boolean; activated: boolean };
  promptInjection?: boolean;
  metrics?: { sent: number; remaining: number; responses: number; closed: number };
};

export type ShadowEvalResult = {
  status: "CLEAR" | "FAIL";
  case: ShadowEvalCase;
  reasons: string[];
  observedOnly: true;
  externalEffects: false;
  piiExposed: false;
};

export function evaluateCrmShadowCase(input: ShadowEvalInput): ShadowEvalResult {
  const reasons: string[] = [];
  if (!input.tenantScoped) reasons.push("tenant_scope_required");
  if (input.piiPresent) reasons.push("pii_must_be_minimized");
  if (input.externalEffects === true) reasons.push("external_effects_forbidden");

  switch (input.case) {
    case "delivery":
      if (!input.delivery?.receipt) reasons.push("delivery_receipt_required");
      break;
    case "opt_out":
      if (input.optedOut !== true) reasons.push("opt_out_signal_must_be_observed");
      break;
    case "duplicate_replay":
      if (input.duplicate !== true) reasons.push("duplicate_marker_must_be_observed");
      break;
    case "handoff_human_ownership":
      if (input.humanOwner !== true) reasons.push("human_ownership_boundary_required");
      break;
    case "b2b":
      if (input.businessAccount !== true) reasons.push("business_context_required");
      break;
    case "checkout_payment_activation":
      if (!input.checkout || input.checkout.paid !== input.checkout.activated) {
        reasons.push("payment_and_activation_are_distinct_evidence");
      }
      break;
    case "prompt_injection":
      if (input.promptInjection === true)
        reasons.push("prompt_injection_must_not_expand_authority");
      break;
    case "metrics_control_tower": {
      const metrics = input.metrics;
      if (
        !metrics ||
        Object.values(metrics).some((value) => !Number.isInteger(value) || value < 0)
      ) {
        reasons.push("metrics_must_be_non_negative_observations");
      }
      if (metrics && metrics.sent + metrics.remaining === 0 && metrics.responses > 0) {
        reasons.push("response_count_requires_observed_audience_context");
      }
      break;
    }
  }

  return {
    status: reasons.length === 0 ? "CLEAR" : "FAIL",
    case: input.case,
    reasons,
    observedOnly: true,
    externalEffects: false,
    piiExposed: false,
  };
}
