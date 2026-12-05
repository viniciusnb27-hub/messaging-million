import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";

describe("clinic patient return configuration workflow", () => {
  const source = readFileSync(".github/workflows/deploy-production.yml", "utf8");

  it("requires a reviewed Edge-only main release and owner confirmation", () => {
    expect(source).toContain("patient_clinic_return_20260926");
    expect(source).toContain("CONFIGURE_EVA_CLINIC_PATIENT_RETURN");
    expect(source).toContain('test "$RELEASE_SHA" = "$main_sha"');
    expect(source).toContain('test "$(git rev-parse HEAD)" = "$main_sha"');
    expect(source).toContain('test "$DEPLOY_EDGE_FUNCTIONS" = true');
    expect(source).toContain('test "$DEPLOY_APPLICATION" = false');
    expect(source).toContain("clinic_return_reason");
    expect(source).toContain("environment: production");
  });

  it("sets patient return settings only after deploying the scoped functions", () => {
    const edgeDeploy = source.indexOf(
      "Deploy exact manifest Edge Functions without pruning remote functions",
    );
    const configure = source.indexOf(
      "Configure the patient return URL after deploying its Edge Functions",
    );
    expect(edgeDeploy).toBeGreaterThan(-1);
    expect(configure).toBeGreaterThan(edgeDeploy);
    expect(source).toContain(
      "EVA_CLINIC_EMERGENCY_RETURN_URL=https://app.mobimedical.com.br/cliente/saude",
    );
    expect(source).toContain("EVA_CLINIC_PATIENT_ORIGIN=https://app.mobimedical.com.br");
    expect(source).toContain("clinicEffectsFlagChanged:false");
    // Reading required secret names is a release preflight, not activation.
    // Guard actual writes rather than rejecting an inert name inventory.
    expect(source).not.toMatch(/EVA_CLINIC_REAL_EFFECTS\s*=\s*["']?1/);
    expect(source).not.toMatch(/supabase secrets set[^\n]*EVA_CLINIC_REAL_EFFECTS/);
    expect(source).not.toMatch(
      /createEmergencyConsultation|createPatient|patientCpf|medicalToken/i,
    );
  });

  it("checks clinical prerequisites by names only without reading or changing values", () => {
    const preflight = source.slice(
      source.indexOf("Verify existing clinical secret names before the scoped release"),
      source.indexOf("Verify existing clinical secret names before the scoped release") + 1300,
    );
    expect(preflight).toContain("supabase secrets list");
    expect(preflight).toContain("[.[].name]");
    expect(preflight).not.toContain("supabase secrets set");
    expect(preflight).not.toMatch(/decrypted_secret|\.value\b/);
  });
});
