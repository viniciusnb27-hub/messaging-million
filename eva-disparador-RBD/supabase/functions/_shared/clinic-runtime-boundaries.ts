/**
 * Pure, dependency-free clinic boundaries shared by Edge Functions and local
 * contract tests.  Keeping these guards here makes the fail-closed behavior
 * observable without exercising a ClinicProvider.
 */
export const CLINIC_APPOINTMENT_ACTIONS = ["recheck", "commit"] as const;

export type ClinicAppointmentAction = (typeof CLINIC_APPOINTMENT_ACTIONS)[number];

export const DRY_RUN_PATIENT_SESSION_SCOPE = "patient-session" as const;
export const DRY_RUN_PATIENT_SESSION_TTL_MS = 15 * 60 * 1000;

export function isClinicAppointmentAction(value: unknown): value is ClinicAppointmentAction {
  return (
    typeof value === "string" && (CLINIC_APPOINTMENT_ACTIONS as readonly string[]).includes(value)
  );
}

export function createDryRunPatientSession(options?: {
  now?: number;
  tokenFactory?: () => string;
}) {
  const now = options?.now ?? Date.now();
  const token = options?.tokenFactory?.() ?? crypto.randomUUID();

  return {
    // This is intentionally synthetic: dry-run can demonstrate the client
    // contract but cannot mint, persist, or dispatch a provider credential.
    magic_link: `https://exemplo.dryrun/patient-login/DRYRUN-${token}`,
    expires_at: new Date(now + DRY_RUN_PATIENT_SESSION_TTL_MS).toISOString(),
    scope: DRY_RUN_PATIENT_SESSION_SCOPE,
    message: "dry-run",
  };
}
