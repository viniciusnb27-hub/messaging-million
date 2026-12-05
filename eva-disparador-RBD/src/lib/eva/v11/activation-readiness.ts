/**
 * Offline activation control-plane. This module only evaluates supplied,
 * already-redacted facts; it never reads secrets or performs side effects.
 */

export type GateStatus = "ready" | "blocked";

export type ReadinessFacts = {
  clinic: { apiReachable: boolean; contractValidated: boolean };
  finance: { approvalPathValidated: boolean; providerCanaryAuthorized: boolean };
};

export type ActivationReadiness = {
  status: GateStatus;
  outbound: { campaigns: "paused"; email: "draft" };
  gates: {
    clinic: GateStatus;
    finance: GateStatus;
  };
  blockers: string[];
};

export function evaluateActivationReadiness(facts: ReadinessFacts): ActivationReadiness {
  const blockers: string[] = [];
  const clinicReady = facts.clinic.apiReachable && facts.clinic.contractValidated;
  const financeReady =
    facts.finance.approvalPathValidated && facts.finance.providerCanaryAuthorized;

  if (!clinicReady) blockers.push("clinic_gate");
  if (!financeReady) blockers.push("finance_gate");

  return {
    status: blockers.length === 0 ? "ready" : "blocked",
    // Safety invariant: preparation can never enable outbound delivery.
    outbound: { campaigns: "paused", email: "draft" },
    gates: {
      clinic: clinicReady ? "ready" : "blocked",
      finance: financeReady ? "ready" : "blocked",
    },
    blockers,
  };
}
