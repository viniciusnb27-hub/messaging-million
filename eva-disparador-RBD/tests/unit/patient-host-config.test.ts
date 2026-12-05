import { afterEach, describe, expect, it, vi } from "vitest";

vi.mock("@/integrations/supabase/client", () => ({ supabase: { rpc: vi.fn() } }));
import {
  EVA_PATIENT_HOST,
  EVA_PATIENT_HOST_ENV,
  configuredPatientHost,
  isEvaPatientHost,
  patientHostRequestDecision,
  resolvePatientHost,
} from "@/lib/patient-host";
import { createPatientAuthResponse } from "@/lib/patient-auth-server";
import { patientPortalClinicReturnUrl } from "@/lib/patient-clinic-return";
import { proposalSentMessage } from "@/lib/eva/seller-handoff-client";

const HOMOLOG_HOST = "paciente-homolog.yattatecnologia.com";

function sessionRequest(host: string) {
  return new Request(`https://${host}/api/patient-auth/session`, { headers: { host } });
}

afterEach(() => {
  vi.unstubAllEnvs();
});

describe("runtime patient host (EVA_PATIENT_HOST)", () => {
  it("defaults to the production host when unset, empty or invalid", () => {
    expect(EVA_PATIENT_HOST_ENV).toBe("EVA_PATIENT_HOST");
    expect(configuredPatientHost({})).toBe(EVA_PATIENT_HOST);
    for (const value of [
      "",
      "   ",
      "*.yattatecnologia.com",
      "*",
      `${HOMOLOG_HOST},${EVA_PATIENT_HOST}`,
      `${HOMOLOG_HOST} ${EVA_PATIENT_HOST}`,
      `${HOMOLOG_HOST}:8443`,
      `https://${HOMOLOG_HOST}`,
      `${HOMOLOG_HOST}/cliente`,
      "localhost",
      "10.0.0.1",
      "-bad.yattatecnologia.com",
    ]) {
      expect(resolvePatientHost(value), value).toBe(EVA_PATIENT_HOST);
    }
  });

  it("accepts exactly one homologation host, normalized", () => {
    expect(configuredPatientHost({ [EVA_PATIENT_HOST_ENV]: HOMOLOG_HOST })).toBe(HOMOLOG_HOST);
    expect(resolvePatientHost(" PACIENTE-HOMOLOG.YattaTecnologia.com. ")).toBe(HOMOLOG_HOST);
  });

  it("reads the server env at runtime, not at build time", () => {
    expect(configuredPatientHost()).toBe(EVA_PATIENT_HOST);
    vi.stubEnv(EVA_PATIENT_HOST_ENV, HOMOLOG_HOST);
    expect(configuredPatientHost()).toBe(HOMOLOG_HOST);
  });

  it("allows only the configured host; production and lookalikes are denied", () => {
    vi.stubEnv(EVA_PATIENT_HOST_ENV, HOMOLOG_HOST);
    expect(isEvaPatientHost(HOMOLOG_HOST)).toBe(true);
    expect(isEvaPatientHost(EVA_PATIENT_HOST)).toBe(false);
    expect(isEvaPatientHost(`evil.${HOMOLOG_HOST}`)).toBe(false);
    expect(isEvaPatientHost(`${HOMOLOG_HOST}:443`)).toBe(false);
    expect(patientHostRequestDecision(HOMOLOG_HOST, "/crm")).toBe("deny");
    expect(patientHostRequestDecision(HOMOLOG_HOST, "/cliente/saude")).toBe("allow");
    expect(patientHostRequestDecision(EVA_PATIENT_HOST, "/crm")).toBe("not_patient_host");
  });

  it("keeps the homologation host denied when the env is not set", () => {
    expect(isEvaPatientHost(HOMOLOG_HOST)).toBe(false);
    expect(patientHostRequestDecision(HOMOLOG_HOST, "/cliente/saude")).toBe("not_patient_host");
  });
});

describe("patient BFF on the configured host", () => {
  it("answers on the configured host and refuses any other host", async () => {
    const homologEnv = { [EVA_PATIENT_HOST_ENV]: HOMOLOG_HOST };
    const allowed = await createPatientAuthResponse(sessionRequest(HOMOLOG_HOST), {
      env: homologEnv,
    });
    expect(allowed.status).toBe(200);
    expect(await allowed.json()).toEqual({ enabled: false, state: "anonymous" });

    const production = await createPatientAuthResponse(sessionRequest(EVA_PATIENT_HOST), {
      env: homologEnv,
    });
    expect(production.status).toBe(404);

    const unconfigured = await createPatientAuthResponse(sessionRequest(HOMOLOG_HOST), { env: {} });
    expect(unconfigured.status).toBe(404);
  });

  it("requires the configured origin on POST", async () => {
    const response = await createPatientAuthResponse(
      new Request(`https://${HOMOLOG_HOST}/api/patient-auth/otp/request`, {
        method: "POST",
        headers: {
          host: HOMOLOG_HOST,
          origin: `https://${EVA_PATIENT_HOST}`,
          "content-type": "application/json",
        },
        body: "{}",
      }),
      { env: { [EVA_PATIENT_HOST_ENV]: HOMOLOG_HOST, EVA_PATIENT_AUTH_ENABLED: "true" } },
    );
    expect(response.status).toBe(403);
    expect(await response.json()).toEqual({ error: "origin_denied" });
  });
});

describe("patient links follow the configured host", () => {
  it("sends the clinic return and the seller message to the homologation portal", () => {
    vi.stubEnv(EVA_PATIENT_HOST_ENV, HOMOLOG_HOST);
    expect(
      patientPortalClinicReturnUrl(
        "crm.yattatecnologia.com",
        "/cliente/saude",
        "?consultation_code=PA123&status=CANCELED",
      ),
    ).toBe(`https://${HOMOLOG_HOST}/cliente/saude?consultation_code=PA123&status=CANCELED`);
    expect(proposalSentMessage("Maria", null)).toContain(`portal: ${HOMOLOG_HOST} →`);
  });

  it("keeps the production portal by default", () => {
    expect(proposalSentMessage("Maria", null)).toContain(`portal: ${EVA_PATIENT_HOST} →`);
  });
});
