import { afterEach, describe, expect, it, vi } from "vitest";
import {
  configuredPatientOrigin,
  PRODUCTION_PATIENT_ORIGIN,
  resolvePatientOrigin,
} from "../../supabase/functions/_shared/patient-origin";
import { hasAllowedOrigin } from "../../supabase/functions/_shared/patient-self-registration";
import {
  browserOriginAllowList,
  isAllowedBrowserOrigin,
} from "../../supabase/functions/_shared/request-security-core";

const HOMOLOG = "https://paciente-homolog.yattatecnologia.com";

function stubPatientOrigin(value: string | undefined) {
  vi.stubGlobal("Deno", {
    env: { get: (name: string) => (name === "EVA_CLINIC_PATIENT_ORIGIN" ? value : undefined) },
  });
}

function withOrigin(origin: string) {
  return new Request("https://edge.example/functions/v1/x", {
    method: "POST",
    headers: { origin },
  });
}

afterEach(() => {
  vi.unstubAllGlobals();
});

describe("patient origin for Edge Functions", () => {
  it("defaults to the production patient origin", () => {
    expect(PRODUCTION_PATIENT_ORIGIN).toBe("https://app.mobimedical.com.br");
    expect(resolvePatientOrigin(undefined)).toBe(PRODUCTION_PATIENT_ORIGIN);
    expect(resolvePatientOrigin("")).toBe(PRODUCTION_PATIENT_ORIGIN);
    expect(configuredPatientOrigin()).toBe(PRODUCTION_PATIENT_ORIGIN);
  });

  it("accepts one exact https origin from the function secret", () => {
    expect(resolvePatientOrigin(HOMOLOG)).toBe(HOMOLOG);
    expect(resolvePatientOrigin(` ${HOMOLOG} `)).toBe(HOMOLOG);
    stubPatientOrigin(HOMOLOG);
    expect(configuredPatientOrigin()).toBe(HOMOLOG);
  });

  it.each([
    "http://paciente-homolog.yattatecnologia.com",
    "https://paciente-homolog.yattatecnologia.com/",
    "https://paciente-homolog.yattatecnologia.com/cliente/saude",
    "https://paciente-homolog.yattatecnologia.com:8443",
    "https://*.yattatecnologia.com",
    "https://paciente-homolog.yattatecnologia.com,https://attacker.example",
    "https://user@paciente-homolog.yattatecnologia.com",
    "https://PACIENTE-HOMOLOG.yattatecnologia.com",
    "https://localhost",
    "*",
  ])("falls back to production for invalid value %s", (value) => {
    expect(resolvePatientOrigin(value)).toBe(PRODUCTION_PATIENT_ORIGIN);
  });

  it("keeps production behaviour when the secret is absent", () => {
    stubPatientOrigin(undefined);
    expect(hasAllowedOrigin(withOrigin(PRODUCTION_PATIENT_ORIGIN))).toBe(true);
    expect(hasAllowedOrigin(withOrigin(HOMOLOG))).toBe(false);

    const allowList = browserOriginAllowList("", undefined);
    expect(isAllowedBrowserOrigin(PRODUCTION_PATIENT_ORIGIN, allowList)).toBe(true);
    expect(isAllowedBrowserOrigin(HOMOLOG, allowList)).toBe(false);
  });

  it("allows only the configured origin and still denies any other origin", () => {
    stubPatientOrigin(HOMOLOG);
    expect(hasAllowedOrigin(withOrigin(HOMOLOG))).toBe(true);
    expect(hasAllowedOrigin(withOrigin(PRODUCTION_PATIENT_ORIGIN))).toBe(false);
    expect(hasAllowedOrigin(withOrigin("https://attacker.example"))).toBe(false);
    expect(hasAllowedOrigin(withOrigin(`${HOMOLOG}.attacker.example`))).toBe(false);

    const allowList = browserOriginAllowList("https://crm-homolog.yattatecnologia.com", HOMOLOG);
    expect(isAllowedBrowserOrigin(HOMOLOG, allowList)).toBe(true);
    expect(isAllowedBrowserOrigin(PRODUCTION_PATIENT_ORIGIN, allowList)).toBe(false);
    expect(isAllowedBrowserOrigin("https://attacker.example", allowList)).toBe(false);
  });

  it("ignores an invalid secret and keeps denying the homolog origin", () => {
    stubPatientOrigin(`${HOMOLOG}/cliente`);
    expect(hasAllowedOrigin(withOrigin(PRODUCTION_PATIENT_ORIGIN))).toBe(true);
    expect(hasAllowedOrigin(withOrigin(HOMOLOG))).toBe(false);
  });
});
