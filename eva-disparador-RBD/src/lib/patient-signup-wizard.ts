// Sign-up wizard of the patient portal (/login?cadastro=1): one question per
// step. The server calls and their contract are the ones the one-page form
// used (registration/start, registration/complete, /pin, privacy and terms
// acceptance); this module only holds the order of the steps, the field rules
// and which step a refusal points to.
import { isValidCpf } from "@/lib/patient-plan-selection";
import { patientWhatsAppPhone } from "@/lib/patient-phone-format";

export type PatientSignupKind = "person" | "company";
export type PatientSignupStep =
  | "kind"
  | "company"
  | "name"
  | "cpf"
  | "phone"
  | "review"
  | "code"
  | "pin"
  | "privacy"
  | "terms"
  | "done";
/** Steps that only edit a field (the review step links back to them). */
export type PatientSignupField = "name" | "cpf" | "phone" | "consent";

const ALL_STEPS: PatientSignupStep[] = [
  "kind",
  "company",
  "name",
  "cpf",
  "phone",
  "review",
  "code",
  "pin",
  "privacy",
  "terms",
  "done",
];

/** The steps of this sign-up, in order ("company" only for a company). */
export function patientSignupSteps(kind: PatientSignupKind): PatientSignupStep[] {
  return ALL_STEPS.filter((step) => step !== "company" || kind === "company");
}

/** "Passo X de N" counts every step but the final one. */
export function patientSignupProgress(kind: PatientSignupKind, step: PatientSignupStep) {
  const steps = patientSignupSteps(kind);
  const total = steps.length - 1;
  const index = Math.max(0, steps.indexOf(step));
  return { number: Math.min(index + 1, total), total, done: step === "done" };
}

/**
 * Where "Voltar" goes. Before the code: the previous question. From the code:
 * back to the review (a new code is asked only if the data changed). Once the
 * account exists (PIN, legal texts, done) there is no going back.
 */
export function patientSignupPreviousStep(
  kind: PatientSignupKind,
  step: PatientSignupStep,
): PatientSignupStep | null {
  if (step === "code") return "review";
  if (["kind", "pin", "privacy", "terms", "done"].includes(step)) return null;
  const steps = patientSignupSteps(kind);
  return steps[steps.indexOf(step) - 1] ?? null;
}

export const PATIENT_SIGNUP_MESSAGES = {
  nameInvalid: "Informe seu nome completo.",
  cpfInvalid: "CPF inválido. Confira os 11 números e tente de novo.",
  phoneInvalid:
    "Informe o celular com WhatsApp e DDD. Pode ser com ou sem o 9 na frente e com ou sem +55. Exemplo: (41) 99999-9999.",
  phoneLandline:
    "Este número parece ser de telefone fixo, que não recebe o código. Informe um celular com WhatsApp e DDD. Exemplo: (41) 99999-9999.",
  consentRequired: "Para continuar, confirme a autorização de uso dos dados para este cadastro.",
  unavailable: "O sistema está instável agora. Aguarde alguns minutos e tente de novo.",
  requestUnavailable:
    "Não foi possível solicitar o código agora. Tente novamente. Se você já fez o cadastro, use Entrar com código.",
  resendRestart:
    "Não foi possível confirmar o reenvio. Se você já concluiu seu cadastro, use Entrar com código. Caso contrário, aguarde um minuto e tente novamente.",
  // Said only after the phone was confirmed by the code, never before.
  cpfInUse:
    "Este CPF já tem cadastro no sistema. Toque em “Já tenho cadastro: entrar com código”: o código vai para o WhatsApp já cadastrado. Se você trocou de número ou o código não chegar, fale com a equipe MobiMedical pelo WhatsApp.",
  generic:
    "Não foi possível concluir esta etapa. Confira os dados e tente novamente. Se o problema continuar, fale com a equipe MobiMedical.",
  codeFormat: "Digite os 6 números do código que chegou no WhatsApp.",
} as const;

/**
 * CPF already on record with another number (20261029460000): the code never goes to the
 * typed number, only to the number on record, named by its last two digits.
 */
export function patientSignupRecordPhoneMessage(tail: string) {
  return `Este CPF já tem cadastro. Enviamos o código para o celular terminado em ${tail}, o do cadastro. Se você não usa mais esse número, fale com a equipe MobiMedical pelo WhatsApp.`;
}

export type PatientSignupFieldError = { field: PatientSignupField; message: string };

export function normalizePatientSignupName(value: string) {
  return value.trim().replace(/\s+/g, " ");
}

/** Field rules checked before any request (the server answers them by name too). */
export function patientSignupFieldError(
  field: PatientSignupField,
  values: { fullName: string; cpf: string; phone: string; consent: boolean },
): string | null {
  if (field === "name") {
    const name = normalizePatientSignupName(values.fullName);
    return name.length < 3 || name.length > 160 || !/\p{L}/u.test(name)
      ? PATIENT_SIGNUP_MESSAGES.nameInvalid
      : null;
  }
  if (field === "cpf")
    return isValidCpf(values.cpf.replace(/\D/g, "").slice(0, 11))
      ? null
      : PATIENT_SIGNUP_MESSAGES.cpfInvalid;
  if (field === "phone") {
    const phone = patientWhatsAppPhone(values.phone);
    return phone.ok
      ? null
      : phone.reason === "landline"
        ? PATIENT_SIGNUP_MESSAGES.phoneLandline
        : PATIENT_SIGNUP_MESSAGES.phoneInvalid;
  }
  return values.consent ? null : PATIENT_SIGNUP_MESSAGES.consentRequired;
}

/** The first field the review cannot send, in the order the steps ask them. */
export function patientSignupFirstInvalid(values: {
  fullName: string;
  cpf: string;
  phone: string;
  consent: boolean;
}): PatientSignupFieldError | null {
  for (const field of ["name", "cpf", "phone", "consent"] as const) {
    const message = patientSignupFieldError(field, values);
    if (message) return { field, message };
  }
  return null;
}

/**
 * The patient BFF names the field it refused on registration/start; the
 * wizard sends the patient back to that step with the reason.
 */
export function patientSignupRequestError(code: string): PatientSignupFieldError | null {
  switch (code) {
    case "registration_name_invalid":
      return { field: "name", message: PATIENT_SIGNUP_MESSAGES.nameInvalid };
    case "registration_cpf_invalid":
      return { field: "cpf", message: PATIENT_SIGNUP_MESSAGES.cpfInvalid };
    case "registration_phone_invalid":
      return { field: "phone", message: PATIENT_SIGNUP_MESSAGES.phoneInvalid };
    case "registration_phone_landline":
      return { field: "phone", message: PATIENT_SIGNUP_MESSAGES.phoneLandline };
    default:
      return null;
  }
}

/** Answer of eva_patient_clinic_trial_signup_grant (20261028100000), as the portal reads it. */
export type PatientSignupTrial = {
  outcome: "GRANTED" | "EXISTING" | "DISABLED" | "SKIPPED" | "DENIED";
  status?: string;
  effectiveStatus?: string;
  label?: string | null;
};

/** The first free consultation is live only when the trial is ATIVA and not used up. */
export function patientSignupTrialActive(trial: PatientSignupTrial | null | undefined) {
  return (
    !!trial &&
    (trial.outcome === "GRANTED" || trial.outcome === "EXISTING") &&
    trial.status === "ATIVA" &&
    trial.effectiveStatus === "ATIVA"
  );
}
