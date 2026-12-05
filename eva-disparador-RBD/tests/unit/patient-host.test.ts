import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";
import {
  EVA_PATIENT_HOST,
  PATIENT_RELEASE_PATH,
  isEvaPatientAppPath,
  isEvaPatientHost,
  patientHostRequestDecision,
} from "@/lib/patient-host";

describe("patient hostname isolation", () => {
  it("recognizes only the normalized exact patient hostname", () => {
    expect(isEvaPatientHost(EVA_PATIENT_HOST)).toBe(true);
    expect(isEvaPatientHost("APP.MOBIMEDICAL.COM.BR.")).toBe(true);
    expect(isEvaPatientHost(`www.${EVA_PATIENT_HOST}`)).toBe(false);
    expect(isEvaPatientHost(`evil.${EVA_PATIENT_HOST}`)).toBe(false);
    expect(isEvaPatientHost(`${EVA_PATIENT_HOST}:443`)).toBe(false);
    expect(isEvaPatientHost("crm.yattatecnologia.com")).toBe(false);
  });

  it("keeps the client router to the minimum patient app paths", () => {
    for (const pathname of [
      "/planos",
      "/login",
      "/reset-password",
      "/primeiro-acesso",
      "/entrada-clinica",
      "/cliente/saude",
      "/cliente/empresa",
    ]) {
      expect(isEvaPatientAppPath(pathname)).toBe(true);
    }
    for (const pathname of [
      "/",
      PATIENT_RELEASE_PATH,
      "/crm",
      "/cliente/saude/admin",
      "/cliente/empresa/admin",
      "/mcp",
      "/api/eva-llm/chat",
    ]) {
      expect(isEvaPatientAppPath(pathname)).toBe(false);
    }
  });

  it("fails closed for operational routes and internal endpoints on the patient Host", () => {
    for (const pathname of [
      "/crm",
      "/mcp",
      "/internal/observability/v1/snapshot",
      "/api/eva-llm/chat",
      "/healthz",
      "/readyz",
    ]) {
      expect(patientHostRequestDecision(EVA_PATIENT_HOST, pathname)).toBe("deny");
    }
  });

  it("permits only patient pages and render assets on the patient Host", () => {
    for (const pathname of [
      "/",
      "/login",
      "/reset-password",
      "/primeiro-acesso",
      "/entrada-clinica",
      "/cliente/saude",
      "/planos",
      "/api/patient-public/plans",
      "/cliente/empresa",
      PATIENT_RELEASE_PATH,
      "/assets/index.js",
      "/brand/eva.svg",
      "/fonts/montserrat/montserrat-latin-wght.woff2",
      "/favicon.ico",
    ]) {
      expect(patientHostRequestDecision(EVA_PATIENT_HOST, pathname)).toBe("allow");
    }
  });

  it("allows only the five limited first-access BFF actions on the patient Host", () => {
    for (const pathname of [
      "/api/patient-auth/first-access/redeem",
      "/api/patient-auth/first-access/session",
      "/api/patient-auth/first-access/pin",
      "/api/patient-auth/first-access/unlock",
      "/api/patient-auth/first-access/logout",
    ]) {
      expect(patientHostRequestDecision(EVA_PATIENT_HOST, pathname)).toBe("allow");
    }

    for (const pathname of [
      "/api/patient-auth/first-access/admin",
      "/api/patient-auth/first-access/unknown",
      "/api/patient-auth/first-access/session/",
      "/api/patient-auth/first-access//session",
      "/api/patient-auth//first-access/session",
      "/api/patient-auth/first-access/session/admin",
      "/api/patient-auth/first-access/session?admin=true",
      "/api/patient-auth/first-access/session%2Fadmin",
    ]) {
      expect(patientHostRequestDecision(EVA_PATIENT_HOST, pathname)).toBe("deny");
    }
  });

  it("keeps existing native patient-auth routes allowed without widening their prefix", () => {
    for (const pathname of [
      "/api/patient-auth/session",
      "/api/patient-auth/otp/request",
      "/api/patient-auth/otp/verify",
      "/api/patient-auth/pin",
      "/api/patient-auth/unlock",
      "/api/patient-auth/pin/login",
      "/api/patient-auth/lock",
      "/api/patient-auth/logout",
      "/api/patient-auth/proxy",
      "/api/patient-auth/profile",
      "/api/patient-auth/registration/start",
      "/api/patient-auth/registration/complete",
    ]) {
      expect(patientHostRequestDecision(EVA_PATIENT_HOST, pathname)).toBe("allow");
    }

    expect(patientHostRequestDecision(EVA_PATIENT_HOST, "/api/patient-auth/admin")).toBe("deny");
  });

  it("allows the site pre-registration handoff exchange, and only that exact path", () => {
    // Without it the patient Host answered 404 before the BFF: the token was never redeemed
    // and the sign-up opened empty after every pre-registration on the site.
    expect(
      patientHostRequestDecision(EVA_PATIENT_HOST, "/api/patient-auth/registration/handoff"),
    ).toBe("allow");
    for (const pathname of [
      "/api/patient-auth/registration/handoff/",
      "/api/patient-auth/registration/handoff/admin",
      "/api/patient-auth/registration",
    ]) {
      expect(patientHostRequestDecision(EVA_PATIENT_HOST, pathname)).toBe("deny");
    }
  });

  it("allows the phone enrollment and phone change actions, and only those exact paths", () => {
    // Both screens answered 404 on the patient Host: an old account without a phone stayed
    // stuck on "Cadastre seu celular", and "Trocar número" never showed up.
    for (const pathname of [
      "/api/patient-auth/phone/request",
      "/api/patient-auth/phone/verify",
      "/api/patient-auth/phone-change/status",
      "/api/patient-auth/phone-change/request",
      "/api/patient-auth/phone-change/verify",
    ]) {
      expect(patientHostRequestDecision(EVA_PATIENT_HOST, pathname)).toBe("allow");
    }
    for (const pathname of [
      "/api/patient-auth/phone",
      "/api/patient-auth/phone-change",
      "/api/patient-auth/phone/verify/",
      "/api/patient-auth/phone-change/admin",
    ]) {
      expect(patientHostRequestDecision(EVA_PATIENT_HOST, pathname)).toBe("deny");
    }
  });

  it("allows every route the patient BFF answers", () => {
    // The BFF routes and this allowlist are kept by hand in two files. A route missing here
    // answers 404 on the patient Host before reaching the BFF (handoff and phone, 30/10).
    const server = readFileSync("src/lib/patient-auth-server.ts", "utf8");
    const routes = [...server.matchAll(/path === "(\/[^"]+)"/g)].map((match) => match[1]);
    expect(routes.length).toBeGreaterThan(20);
    for (const route of new Set(routes)) {
      expect(patientHostRequestDecision(EVA_PATIENT_HOST, `/api/patient-auth${route}`), route).toBe(
        "allow",
      );
    }
  });

  it("allows only the exact CNPJ lookup and company request APIs", () => {
    for (const pathname of [
      "/api/patient-auth/company/lookup",
      "/api/patient-auth/company/requests",
    ]) {
      expect(patientHostRequestDecision(EVA_PATIENT_HOST, pathname)).toBe("allow");
    }

    for (const pathname of [
      "/api/patient-auth/company",
      "/api/patient-auth/company/lookup/",
      "/api/patient-auth/company/lookup/admin",
      "/api/patient-auth/company/requests/",
      "/api/patient-auth/company/requests/admin",
      "/api/patient-auth/company/admin",
    ]) {
      expect(patientHostRequestDecision(EVA_PATIENT_HOST, pathname)).toBe("deny");
    }
  });

  it("leaves CRM and forged/noncanonical Hosts on their existing behavior", () => {
    expect(patientHostRequestDecision("crm.yattatecnologia.com", "/crm")).toBe("not_patient_host");
    expect(patientHostRequestDecision(`${EVA_PATIENT_HOST}:443`, "/crm")).toBe("not_patient_host");
    expect(patientHostRequestDecision(null, "/crm")).toBe("not_patient_host");
  });
});
