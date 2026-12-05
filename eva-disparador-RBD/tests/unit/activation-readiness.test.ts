import { describe, expect, it } from "vitest";
import { evaluateActivationReadiness } from "../../src/lib/eva/v11/activation-readiness";

const complete = {
  clinic: { apiReachable: true, contractValidated: true },
  finance: { approvalPathValidated: true, providerCanaryAuthorized: true },
};

describe("activation readiness control-plane", () => {
  it("keeps campaigns paused and email in draft even when gates are ready", () => {
    const result = evaluateActivationReadiness(complete);
    expect(result.status).toBe("ready");
    expect(result.outbound).toEqual({ campaigns: "paused", email: "draft" });
  });

  it("reports clinic and finance blockers without exposing credentials", () => {
    const result = evaluateActivationReadiness({
      clinic: { apiReachable: false, contractValidated: true },
      finance: { approvalPathValidated: true, providerCanaryAuthorized: false },
    });
    expect(result).toMatchObject({
      status: "blocked",
      gates: { clinic: "blocked", finance: "blocked" },
      blockers: ["clinic_gate", "finance_gate"],
      outbound: { campaigns: "paused", email: "draft" },
    });
    expect(JSON.stringify(result)).not.toMatch(/token|secret|password|credential/i);
  });
});
