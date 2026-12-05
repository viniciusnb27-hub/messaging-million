import { useEffect, useState } from "react";
import { evaRpc } from "@/integrations/supabase/rpc";
import { useAuthStore } from "@/stores/authStore";

export type AvailableEmpresa = {
  id: string;
  name: string;
  slug: string;
  role: string;
};

type EmpresaAccessState = {
  userId: string | null;
  empresas: AvailableEmpresa[];
  loading: boolean;
};

export function nextEmpresaAccessState(
  current: EmpresaAccessState,
  userId: string | undefined,
): EmpresaAccessState {
  if (!userId) return { userId: null, empresas: [], loading: false };

  return {
    userId,
    empresas: current.userId === userId ? current.empresas : [],
    loading: true,
  };
}

/**
 * The company list is read by the shell, the sidebar and most pages at the
 * same time. One request per user is shared by every hook instance and kept
 * briefly, instead of each instance calling the RPC on mount.
 */
const EMPRESAS_CACHE_TTL_MS = 60_000;
const empresasCache = new Map<
  string,
  { promise: Promise<AvailableEmpresa[]>; resolvedAt: number | null }
>();

function normalizeEmpresas(data: unknown[] | null | undefined): AvailableEmpresa[] {
  return (data ?? [])
    .filter(
      (row: any): row is AvailableEmpresa =>
        typeof row?.id === "string" &&
        typeof row?.name === "string" &&
        typeof row?.slug === "string" &&
        typeof row?.role === "string",
    )
    .sort((a, b) => a.name.localeCompare(b.name, "pt-BR") || a.id.localeCompare(b.id));
}

function loadAvailableEmpresas(userId: string): Promise<AvailableEmpresa[]> {
  const cached = empresasCache.get(userId);
  if (
    cached &&
    (cached.resolvedAt === null || Date.now() - cached.resolvedAt < EMPRESAS_CACHE_TTL_MS)
  ) {
    return cached.promise;
  }
  const entry = {
    promise: Promise.resolve(evaRpc("eva_list_available_empresas")).then(
      ({ data, error }) => {
        entry.resolvedAt = Date.now();
        if (error) {
          empresasCache.delete(userId);
          return [];
        }
        return normalizeEmpresas(data);
      },
      () => {
        empresasCache.delete(userId);
        return [];
      },
    ),
    resolvedAt: null as number | null,
  };
  empresasCache.set(userId, entry);
  return entry.promise;
}

/** Test and sign-out helper: forgets every cached company list. */
export function resetAvailableEmpresasCache() {
  empresasCache.clear();
}

export function useAvailableEmpresas() {
  const userId = useAuthStore((state) => state.user?.id);
  const [state, setState] = useState<EmpresaAccessState>({
    userId: null,
    empresas: [],
    loading: false,
  });

  useEffect(() => {
    if (!userId) {
      setState((current) => nextEmpresaAccessState(current, userId));
      return;
    }

    let cancelled = false;
    setState((current) => nextEmpresaAccessState(current, userId));

    void loadAvailableEmpresas(userId).then((empresas) => {
      if (cancelled) return;
      setState({ userId, empresas, loading: false });
    });

    return () => {
      cancelled = true;
    };
  }, [userId]);

  const belongsToCurrentUser = state.userId === userId;
  return {
    empresas: belongsToCurrentUser ? state.empresas : [],
    loading: Boolean(userId) && (!belongsToCurrentUser || state.loading),
  };
}
