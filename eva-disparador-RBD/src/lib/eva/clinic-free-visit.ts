// Primeira consulta gratuita (degustação / consulta 207): o que a tela diz quando
// ela já foi usada. A regra fica no banco; aqui só a leitura da recusa.

export const FREE_VISIT_USED_MESSAGE =
  "Você já usou sua primeira consulta gratuita. Escolha um plano para continuar.";

/**
 * True when the server refused the free visit itself (eva_patient_clinic_trial_prepare:
 * "patient_clinic_trial_unavailable": already used, or the patient is already registered
 * at the clinic). Session or consent problems ("patient_clinic_trial_denied") are not this.
 */
export function isFreeVisitRefusal(error: unknown): boolean {
  return error instanceof Error && error.message === "patient_clinic_trial_unavailable";
}
