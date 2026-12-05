const storageKey = (userId: string) => `eva:selected-empresa:${userId}`;
// Keys left by the old company switcher. They are only cleared now: the EVA
// opens in one company, chosen by access, and nobody picks it by hand.
const legacySourceKey = (userId: string) => `eva:selected-empresa-source:${userId}`;
const legacyRecentKey = (userId: string) => `eva:recent-empresas:${userId}`;

function readStorage(read: () => string | null) {
  try {
    return read();
  } catch {
    return null;
  }
}

function writeStorage(write: () => void) {
  try {
    write();
  } catch {
    // Private mode or blocked storage: the selection lasts for this page only.
  }
}

export function getSelectedEmpresaId(userId: string | undefined) {
  if (!userId || typeof window === "undefined") return null;
  const key = storageKey(userId);
  const persistentSelection = readStorage(() => window.localStorage.getItem(key));
  if (persistentSelection) return persistentSelection;

  const legacySelection = readStorage(() => window.sessionStorage.getItem(key));
  if (legacySelection) writeStorage(() => window.localStorage.setItem(key, legacySelection));
  return legacySelection;
}

export function setSelectedEmpresaId(userId: string, empresaId: string) {
  const key = storageKey(userId);
  writeStorage(() => {
    window.localStorage.setItem(key, empresaId);
    window.sessionStorage.removeItem(key);
    window.localStorage.removeItem(legacySourceKey(userId));
    window.localStorage.removeItem(legacyRecentKey(userId));
  });
}

export type EmpresaRankingInput = {
  id: string;
  name: string;
  /** Access richness from the runtime context; null while unknown or unreadable. */
  score: number | null;
};

/**
 * Company order: richest access first (C-Level owner, then executive feature
 * flags and capabilities), then the name and id. Deterministic for the same
 * input.
 */
export function rankEmpresasForDefault(empresas: EmpresaRankingInput[]) {
  return [...empresas]
    .sort(
      (a, b) =>
        (b.score ?? 0) - (a.score ?? 0) ||
        a.name.localeCompare(b.name, "pt-BR") ||
        a.id.localeCompare(b.id),
    )
    .map((empresa) => empresa.id);
}

/**
 * The EVA has a single view. With a ranking (callers pass
 * rankEmpresasForDefault) it is always the first ranked company, so a pick
 * left by the old switcher does not stick. Without one, a stored company that
 * is still available is kept; otherwise the first available id.
 */
export function ensureSelectedEmpresaId(
  userId: string | undefined,
  availableIds: string[],
  rankedIds?: string[],
) {
  if (!userId || typeof window === "undefined" || availableIds.length === 0) return null;
  const selected = getSelectedEmpresaId(userId);
  const ranked = rankedIds?.find((id) => availableIds.includes(id));
  const empresaId =
    ranked ?? (selected && availableIds.includes(selected) ? selected : availableIds[0]);
  if (empresaId !== selected) setSelectedEmpresaId(userId, empresaId);
  return empresaId;
}

export function clearSelectedEmpresaId(userId: string | undefined) {
  if (!userId || typeof window === "undefined") return;
  const key = storageKey(userId);
  writeStorage(() => {
    window.localStorage.removeItem(key);
    window.sessionStorage.removeItem(key);
    window.localStorage.removeItem(legacySourceKey(userId));
    window.localStorage.removeItem(legacyRecentKey(userId));
  });
}
