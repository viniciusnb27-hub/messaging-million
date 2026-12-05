import { isEvaPatientHost } from "@/lib/patient-host";

export type LoginSurface = "patient" | "staff";

/** Query flag that opens the patient flow on a non-patient host (crm, localhost). */
export const PATIENT_LOGIN_QUERY = "acesso";
export const PATIENT_LOGIN_QUERY_VALUE = "paciente";

/**
 * Presentation-only decision for the shared /login screen: the patient portal
 * host gets the MobiMedical "Acesse sua saúde" flow (CPF or phone first,
 * self-registration, WhatsApp recovery); every other host (crm, localhost) is
 * the EVA management login with e-mail and password up front, unless the
 * person asked for the patient flow with `?acesso=paciente`. Authentication,
 * identifier resolution and authorization stay server-side and unchanged.
 */
export function resolveLoginSurface(host: string | null | undefined, search = ""): LoginSurface {
  if (isEvaPatientHost(host)) return "patient";
  const requested = new URLSearchParams(search).get(PATIENT_LOGIN_QUERY);
  return requested === PATIENT_LOGIN_QUERY_VALUE ? "patient" : "staff";
}

export function currentLoginSurface(search = ""): LoginSurface {
  if (typeof window === "undefined") return "staff";
  return resolveLoginSurface(window.location.host, search);
}

/** The /login URL that opens the patient flow, keeping any post-login destination. */
export function patientLoginPath(search = "") {
  const params = new URLSearchParams(search);
  params.set(PATIENT_LOGIN_QUERY, PATIENT_LOGIN_QUERY_VALUE);
  return `/login?${params.toString()}`;
}
