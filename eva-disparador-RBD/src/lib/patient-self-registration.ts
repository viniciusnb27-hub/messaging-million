// v2: the consent wording now includes the 5-year retention (owner, 26/10). The database
// accepts v1 and v2; the receipt records the version each person accepted.
export const PATIENT_SELF_REGISTRATION_CONSENT_VERSION = "portal-patient-registration-v2";

/**
 * The WhatsApp first-access link (/entrada-clinica) only opens a limited
 * session. Its CPF and name are kept per tab, never in the URL, so the
 * "Criar minha conta e escolher o plano" sign-up starts filled in.
 */
const SIGNUP_PREFILL_KEY = "eva-patient-signup-prefill";

export type PatientSignupPrefill = { cpf?: string; fullName?: string };

export function rememberPatientSignupPrefill(value: PatientSignupPrefill) {
  try {
    const current = readPatientSignupPrefill();
    window.sessionStorage.setItem(SIGNUP_PREFILL_KEY, JSON.stringify({ ...current, ...value }));
  } catch {
    // Storage blocked: the sign-up simply starts empty.
  }
}

export function readPatientSignupPrefill(): PatientSignupPrefill {
  try {
    const value = JSON.parse(window.sessionStorage.getItem(SIGNUP_PREFILL_KEY) ?? "{}") as unknown;
    if (!value || typeof value !== "object") return {};
    const { cpf, fullName } = value as Record<string, unknown>;
    return {
      ...(typeof cpf === "string" && /^\d{11}$/.test(cpf) ? { cpf } : {}),
      ...(typeof fullName === "string" && fullName.length <= 120 ? { fullName } : {}),
    };
  } catch {
    return {};
  }
}

export function forgetPatientSignupPrefill() {
  try {
    window.sessionStorage.removeItem(SIGNUP_PREFILL_KEY);
  } catch {
    // Nothing to clean when storage is blocked.
  }
}
