import { isValidCpf } from "@/lib/patient-plan-selection";
import { patientPhoneDigits, patientWhatsAppPhone } from "@/lib/patient-phone-format";

/**
 * Dependente exige CPF válido e celular (decisão do dono, 28/10/2026). A mesma regra roda
 * no banco (private.eva_dependente_contato_check); aqui ela só avisa antes de enviar.
 * O celular do titular pode ser reaproveitado (menor sem celular).
 */
export type DependentContactCode =
  | "patient_dependent_cpf_invalid"
  | "patient_dependent_phone_required"
  | "patient_dependent_phone_invalid";

export const DEPENDENT_CONTACT_MESSAGES: Record<DependentContactCode, string> = {
  patient_dependent_cpf_invalid: "Informe um CPF válido para o dependente (11 números).",
  patient_dependent_phone_required:
    "Informe o celular do dependente, com DDD. Se for menor sem celular, use o celular do titular.",
  patient_dependent_phone_invalid:
    "Confira o celular do dependente: precisa ter DDD e ser um celular (começa com 9).",
};

/** Texto em português para um código do banco, ou null quando o código é de outro assunto. */
export function dependentContactMessage(code: unknown): string | null {
  return typeof code === "string" && code in DEPENDENT_CONTACT_MESSAGES
    ? DEPENDENT_CONTACT_MESSAGES[code as DependentContactCode]
    : null;
}

/** Celular válido (com ou sem +55, com ou sem o 9): devolve DDD + 9 dígitos, ou null. */
export function dependentPhoneDigits(value: string): string | null {
  const phone = patientWhatsAppPhone(value);
  return phone.ok ? phone.national : null;
}

export type DependentContactCheck =
  | { ok: true; cpf: string; phone: string }
  | { ok: false; code: DependentContactCode; message: string };

/** Valida o par CPF + celular de um dependente, na ordem em que o banco confere. */
export function checkDependentContact(cpf: string, phone: string): DependentContactCheck {
  const cpfOnly = cpf.replace(/\D/g, "");
  if (!isValidCpf(cpfOnly)) return refuse("patient_dependent_cpf_invalid");
  if (!patientPhoneDigits(phone)) return refuse("patient_dependent_phone_required");
  const national = dependentPhoneDigits(phone);
  if (!national) return refuse("patient_dependent_phone_invalid");
  return { ok: true, cpf: cpfOnly, phone: national };
}

function refuse(code: DependentContactCode): DependentContactCheck {
  return { ok: false, code, message: DEPENDENT_CONTACT_MESSAGES[code] };
}
