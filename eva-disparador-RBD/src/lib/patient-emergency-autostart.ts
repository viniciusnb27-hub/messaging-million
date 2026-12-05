// "Iniciar consulta grátis agora" at the end of the portal sign-up: the portal home opens and
// starts the pronto atendimento through the same start as its own button (every check of
// startEmergencySession still applies). The tap on that button is the consent by action, so it
// quotes the same consent text the home quotes under its button.

/** Paid pronto atendimento consent (server version patient-clinic-paid-pa-v1). */
export const PATIENT_PAID_PA_CONSENT_TEXT =
  "Autorizo compartilhar minha identidade clínica para preparar meu pronto atendimento.";

const AUTOSTART_KEY = "evaStartEmergency";

/** Router state for /cliente/saude: start the pronto atendimento once, on arrival. */
export function patientEmergencyAutostartState(): Record<string, true> {
  return { [AUTOSTART_KEY]: true };
}

export function wantsPatientEmergencyAutostart(state: unknown): boolean {
  return (
    !!state &&
    typeof state === "object" &&
    (state as Record<string, unknown>)[AUTOSTART_KEY] === true
  );
}

/** The home only starts by itself within this window after arriving. */
export const PATIENT_EMERGENCY_AUTOSTART_WINDOW_MS = 30_000;
