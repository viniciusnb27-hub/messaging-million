const FOCUS_KEY = "eva.portal.focus";
export const PLAN_UPGRADE_SECTION_ID = "patient-plan-upgrade";

/** O atalho "Fazer upgrade" do Início abre o Financeiro já na seção de upgrade. */
export function requestPlanUpgradeFocus() {
  try {
    sessionStorage.setItem(FOCUS_KEY, "upgrade");
  } catch {
    // sem armazenamento: o Financeiro abre no topo
  }
}

export function takePlanUpgradeFocus() {
  try {
    if (sessionStorage.getItem(FOCUS_KEY) !== "upgrade") return false;
    sessionStorage.removeItem(FOCUS_KEY);
    return true;
  } catch {
    return false;
  }
}
