import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";

describe("bounded clinic runtime activation", () => {
  const source = readFileSync(".github/workflows/activate-eva-clinic-runtime.yml", "utf8");
  it("requires owner confirmation, deployed mainline and an empty clinical queue", () => {
    expect(source).toContain("ENABLE_EVA_MOBIMEDICAL_CLINIC");
    expect(source).toContain('test "$GITHUB_SHA" = "$(git rev-parse origin/main)"');
    expect(source).toContain("^x-eva-release:");
    expect(source).toContain(".[0].active_configs == 1");
    expect(source).toContain(".[0].open_sessions == 0");
    expect(source).toContain(".[0].appointment_requests == 0");
    expect(source).toContain("c.default_agent_id='f900c756-f2ae-4b4c-9afc-d0cf10339364'");
  });
  it("sets only fixed clinic settings after preflight and does not create clinical or financial records", () => {
    expect(source.indexOf("supabase secrets set")).toBeGreaterThan(
      source.indexOf(".[0].exact_config == 1"),
    );
    expect(source).toContain("EVA_CLINIC_REAL_EFFECTS=1");
    expect(source).toContain(
      "EVA_CLINIC_EMERGENCY_RETURN_URL=https://app.mobimedical.com.br/cliente/saude",
    );
    expect(source).toContain("EVA_CLINIC_PATIENT_ORIGIN=https://app.mobimedical.com.br");
    expect(source).toContain("EVA_PUBLIC_ORIGIN=https://crm.yattatecnologia.com");
    expect(source).toContain("providerInvoked:false");
    expect(source).toContain("authenticatedReadinessStillRequired:true");
    expect(source).not.toMatch(
      /createEmergencyConsultation|createPatient|insert into|update public\./i,
    );
  });
});
