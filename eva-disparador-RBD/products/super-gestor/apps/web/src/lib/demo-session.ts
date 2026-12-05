export const DEMO_RESET_EVENT = "yatta:demo-reset";

export function resetDemoSession() {
  if (typeof window !== "undefined") {
    window.dispatchEvent(new Event(DEMO_RESET_EVENT));
  }
}

export function subscribeDemoReset(callback: () => void) {
  if (typeof window === "undefined") return () => undefined;
  window.addEventListener(DEMO_RESET_EVENT, callback);
  return () => window.removeEventListener(DEMO_RESET_EVENT, callback);
}

// ---------------------------------------------------------------------------
// Acesso de demonstração (modo mock)
// ---------------------------------------------------------------------------

/**
 * Perfil do acesso fictício: `partner` é o administrador do parceiro (padrão);
 * `staff` é a equipe Yatta, que também vê a área interna da plataforma.
 */
export type DemoPersona = "partner" | "staff";
export type DemoAuthState = DemoPersona | "signed-out";

/** Chave do sessionStorage: sobrevive ao recarregar a aba, some ao fechá-la. */
export const DEMO_AUTH_STORAGE_KEY = "yatta:demo-auth";

/** E-mail fictício da equipe Yatta no modo demonstração. */
export const DEMO_STAFF_EMAIL = "equipe@yatta.com.br";

function isDemoAuthState(value: unknown): value is DemoAuthState {
  return value === "partner" || value === "staff" || value === "signed-out";
}

/** Estado salvo do acesso de demonstração; sem registro, o parceiro já entra logado. */
export function readDemoAuthState(): DemoAuthState {
  try {
    const value = window.sessionStorage.getItem(DEMO_AUTH_STORAGE_KEY);
    return isDemoAuthState(value) ? value : "partner";
  } catch {
    return "partner";
  }
}

export function writeDemoAuthState(state: DemoAuthState) {
  try {
    window.sessionStorage.setItem(DEMO_AUTH_STORAGE_KEY, state);
  } catch {
    // Sem armazenamento (aba privada, bloqueio): vale só até recarregar.
  }
}

/** Perfil fictício pelo e-mail digitado no login de demonstração. */
export function demoPersonaForEmail(email: string): DemoPersona {
  const normalized = email.trim().toLowerCase();
  return normalized === DEMO_STAFF_EMAIL || normalized.endsWith("@yattatecnologia.com")
    ? "staff"
    : "partner";
}
