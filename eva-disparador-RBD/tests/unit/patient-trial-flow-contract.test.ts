import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";

const page = readFileSync("src/pages/ClientHealthPortalPage.tsx", "utf8");
const client = readFileSync("src/lib/eva/clinic-client.ts", "utf8");

describe("patient trial 207 frontend contract", () => {
  it("requires server eligibility and explicit consent before trial preparation", () => {
    expect(client).toContain('"eva_patient_clinic_trial_eligibility"');
    expect(client).toContain('"eva_patient_clinic_trial_prepare"');
    expect(client).toContain("p_consent_accepted: true");
    expect(page).toContain("trialConsent");
  });

  it("does not offer trial preparation through the paid path", () => {
    expect(page).toContain("trialAvailable && !paidCoverage");
    expect(page).toContain("paidCoverage ?");
  });

  it("passes the provisioning receipt and only reconciles uncertain preparation", () => {
    expect(client).toContain("trial_provisioning_id");
    expect(client).toContain("reconcile_trial");
    expect(page).toContain('prepared.status === "UNKNOWN"');
    expect(page).toContain('prepared.status === "IN_PROGRESS"');
  });

  it("guards duplicate preparation while the mutation is pending", () => {
    expect(page).toContain("trialPreparation.isPending");
    // The pending preparation is a phase of the one pronto atendimento button,
    // which stays disabled for the whole phase.
    expect(page).toContain("paidPreparation.isPending || trialPreparation.isPending");
    expect(page).toContain("paPhase !== null ||");
  });

  it("requires a safe active session URL before navigation", () => {
    expect(page).toContain("isSafeEmergencySessionUrl(result.sessionUrl)");
    expect(page).toContain('result.status === "ACTIVE"');
  });
});
