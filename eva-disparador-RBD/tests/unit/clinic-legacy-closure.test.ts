import { describe, expect, it } from "vitest";
import { readFileSync } from "node:fs";
import {
  LEGACY_CLINIC_PROVIDER_EFFECTS,
  redirectLegacyClinicAction,
} from "../../supabase/functions/_shared/clinic-legacy-closure";

describe("clinical legacy closure", () => {
  it.each([
    "CREATE_TEST_ACCOUNT",
    "CREATE_CLINIC_ACCOUNT",
    "CREATE_CONSULTATION:cpf=123",
    "GET_SPECIALTIES",
  ])("routes %s to authenticated Minha Saúde without exposing identifiers", (marker) => {
    expect(LEGACY_CLINIC_PROVIDER_EFFECTS).toBe(false);
    const result = redirectLegacyClinicAction(`Nome e CPF sensíveis\n${marker}`);
    expect(result).toContain("Minha Saúde");
    expect(result).not.toMatch(/CPF|sensíveis|123|CREATE_|SEND_/);
  });
  it("leaves only the governed video marker for the server-side command", () => {
    expect(redirectLegacyClinicAction("SEND_MAGIC_LINK")).toBe("SEND_MAGIC_LINK");
  });
  it("preserves ordinary messages", () => {
    expect(redirectLegacyClinicAction("Olá, como posso ajudar?")).toBe("Olá, como posso ajudar?");
  });
  it("gates every legacy executor and credential loading independently of agent settings", () => {
    const source = readFileSync("supabase/functions/process-message/index.ts", "utf8");
    expect(source).toContain("if (LEGACY_CLINIC_PROVIDER_EFFECTS && clinicCfg?.enabled");
    expect(source).toMatch(/clinicFlowActive\s*=\s*LEGACY_CLINIC_PROVIDER_EFFECTS\s*&&/);
    expect(source).toContain("const clinicEnabled = LEGACY_CLINIC_PROVIDER_EFFECTS &&");
    expect(source.indexOf("aiResponse = redirectLegacyClinicAction(aiResponse)")).toBeLessThan(
      source.indexOf("const capturedFields:"),
    );
  });
});
