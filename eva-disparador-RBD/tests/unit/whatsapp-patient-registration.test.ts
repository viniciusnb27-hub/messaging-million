import { describe, expect, it } from "vitest";
import {
  EVA_PATIENT_REGISTRATION_MARKER,
  parseWhatsAppPatientRegistrationHandoff,
  whatsappPatientRegistrationHandoffCopy,
} from "../../supabase/functions/_shared/whatsapp-patient-registration";

describe("WhatsApp patient registration handoff", () => {
  it("recognizes only the exact standalone marker and removes it", () => {
    expect(
      parseWhatsAppPatientRegistrationHandoff(
        `Vamos continuar.\n${EVA_PATIENT_REGISTRATION_MARKER}\nObrigada!`,
      ),
    ).toEqual({ requested: true, responseWithoutMarker: "Vamos continuar.\nObrigada!" });
  });

  it("does not accept parameters, a CPF, or a URL as a registration request", () => {
    for (const unsafe of [
      `${EVA_PATIENT_REGISTRATION_MARKER}:52998224725`,
      `${EVA_PATIENT_REGISTRATION_MARKER} https://other.example`,
      `texto ${EVA_PATIENT_REGISTRATION_MARKER}`,
    ]) {
      expect(parseWhatsAppPatientRegistrationHandoff(unsafe)).toEqual({
        requested: false,
        responseWithoutMarker: unsafe,
      });
    }
  });

  it("does not claim that an account, password, or portal access exists", () => {
    const copy = whatsappPatientRegistrationHandoffCopy();
    expect(copy).toContain("ainda não foi criada uma conta nem senha");
    expect(copy).not.toMatch(/https?:\/\//);
    expect(copy).not.toMatch(/[?&](?:cpf|document)=/i);
  });
});
