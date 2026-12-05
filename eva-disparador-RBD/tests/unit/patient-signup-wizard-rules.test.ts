import { describe, expect, it } from "vitest";
import {
  PATIENT_SIGNUP_MESSAGES,
  patientSignupFieldError,
  patientSignupFirstInvalid,
  patientSignupPreviousStep,
  patientSignupProgress,
  patientSignupRequestError,
  patientSignupSteps,
  patientSignupTrialActive,
} from "@/lib/patient-signup-wizard";

const valid = {
  fullName: "Maria Exemplo",
  cpf: "52998224725",
  phone: "41999998888",
  consent: true,
};

describe("sign-up wizard rules", () => {
  it("asks the company step only for a company", () => {
    expect(patientSignupSteps("person")).not.toContain("company");
    expect(patientSignupSteps("company").slice(0, 3)).toEqual(["kind", "company", "name"]);
    expect(patientSignupSteps("person").at(-1)).toBe("done");
  });

  it("counts every step but the end", () => {
    expect(patientSignupProgress("person", "kind")).toEqual({ number: 1, total: 9, done: false });
    expect(patientSignupProgress("company", "company")).toEqual({
      number: 2,
      total: 10,
      done: false,
    });
    expect(patientSignupProgress("person", "done")).toMatchObject({ number: 9, done: true });
  });

  it("goes back only before the account exists", () => {
    expect(patientSignupPreviousStep("person", "kind")).toBeNull();
    expect(patientSignupPreviousStep("person", "name")).toBe("kind");
    expect(patientSignupPreviousStep("company", "name")).toBe("company");
    expect(patientSignupPreviousStep("person", "code")).toBe("review");
    for (const step of ["pin", "privacy", "terms", "done"] as const)
      expect(patientSignupPreviousStep("person", step)).toBeNull();
  });

  it("checks each field with the same rules as the server", () => {
    expect(patientSignupFirstInvalid(valid)).toBeNull();
    expect(patientSignupFieldError("name", { ...valid, fullName: " 12 " })).toBe(
      PATIENT_SIGNUP_MESSAGES.nameInvalid,
    );
    expect(patientSignupFieldError("cpf", { ...valid, cpf: "52998224724" })).toBe(
      PATIENT_SIGNUP_MESSAGES.cpfInvalid,
    );
    expect(patientSignupFieldError("phone", { ...valid, phone: "4132345678" })).toBe(
      PATIENT_SIGNUP_MESSAGES.phoneLandline,
    );
    expect(patientSignupFieldError("phone", { ...valid, phone: "419999" })).toBe(
      PATIENT_SIGNUP_MESSAGES.phoneInvalid,
    );
    // "(41) 9234-5678" is the same mobile with the 9.
    expect(patientSignupFieldError("phone", { ...valid, phone: "4192345678" })).toBeNull();
    expect(patientSignupFirstInvalid({ ...valid, consent: false })).toEqual({
      field: "consent",
      message: PATIENT_SIGNUP_MESSAGES.consentRequired,
    });
    expect(patientSignupFirstInvalid({ ...valid, cpf: "1", phone: "1" })?.field).toBe("cpf");
  });

  it("points a server refusal to its field, and nothing else", () => {
    expect(patientSignupRequestError("registration_name_invalid")?.field).toBe("name");
    expect(patientSignupRequestError("registration_cpf_invalid")?.field).toBe("cpf");
    expect(patientSignupRequestError("registration_phone_landline")).toEqual({
      field: "phone",
      message: PATIENT_SIGNUP_MESSAGES.phoneLandline,
    });
    expect(patientSignupRequestError("patient_auth_unavailable")).toBeNull();
    expect(patientSignupRequestError("authentication_required")).toBeNull();
  });

  it("promises the free consultation only for a live trial", () => {
    expect(
      patientSignupTrialActive({ outcome: "GRANTED", status: "ATIVA", effectiveStatus: "ATIVA" }),
    ).toBe(true);
    expect(
      patientSignupTrialActive({ outcome: "EXISTING", status: "ATIVA", effectiveStatus: "ATIVA" }),
    ).toBe(true);
    // Identity in review (name x CPF): granted but not active yet.
    expect(patientSignupTrialActive({ outcome: "GRANTED", status: "CONCEDIDA" })).toBe(false);
    expect(
      patientSignupTrialActive({
        outcome: "EXISTING",
        status: "ATIVA",
        effectiveStatus: "ENCERRADA",
      }),
    ).toBe(false);
    expect(patientSignupTrialActive({ outcome: "DENIED" })).toBe(false);
    expect(patientSignupTrialActive(null)).toBe(false);
  });
});
