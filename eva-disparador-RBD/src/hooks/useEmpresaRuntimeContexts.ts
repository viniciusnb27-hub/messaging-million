import { useEffect, useState } from "react";
import { evaRpc } from "@/integrations/supabase/rpc";
import type { AvailableEmpresa } from "@/hooks/useAvailableEmpresas";
import { rankEmpresasForDefault } from "@/lib/empresa-selection";
import { EVA_V11_FEATURE_FLAGS, type EvaV11RuntimeContext } from "@/lib/eva/v11/runtime";
import { useAuthStore } from "@/stores/authStore";

/**
 * Runtime contexts of the user's other companies, read with the same RPC as
 * the active one. Used only to choose the company the EVA opens in;
 * every screen still loads its own context and the server re-checks access.
 */
const CACHE_TTL_MS = 60_000;
const cache = new Map<
  string,
  { promise: Promise<EvaV11RuntimeContext | null>; resolvedAt: number | null }
>();

export function fetchEmpresaRuntimeContext(userId: string, empresaId: string) {
  const key = `${userId}:${empresaId}`;
  const cached = cache.get(key);
  if (cached && (cached.resolvedAt === null || Date.now() - cached.resolvedAt < CACHE_TTL_MS))
    return cached.promise;
  const entry = {
    resolvedAt: null as number | null,
    promise: evaRpc("eva_my_runtime_context", { p_empresa_id: empresaId }).then(
      ({ data, error }) => {
        entry.resolvedAt = Date.now();
        return !error && data && typeof data === "object" ? (data as EvaV11RuntimeContext) : null;
      },
      () => {
        entry.resolvedAt = Date.now();
        return null;
      },
    ),
  };
  cache.set(key, entry);
  return entry.promise;
}

/** Test and sign-out helper. */
export function resetEmpresaRuntimeContextCache() {
  cache.clear();
}

/**
 * How much the user can do in a company: the C-Level owner first, then the
 * C-Level role, then each enabled EVA feature flag and capability. Null when
 * the context is unknown or degraded, so it never wins by accident.
 */
export function scoreEmpresaRuntimeContext(context: EvaV11RuntimeContext | null | undefined) {
  if (!context || context.degraded) return null;
  const flags = EVA_V11_FEATURE_FLAGS.filter((flag) => context.featureFlags?.[flag] === true);
  const capabilities = context.capabilities ?? [];
  return (
    (context.ownerCLevel === true ? 1000 : 0) +
    ((context.roles ?? []).includes("c_level") ? 500 : 0) +
    flags.length * 10 +
    (capabilities.includes("*") ? 100 : capabilities.length)
  );
}

export function useEmpresaRuntimeContexts(empresaIds: string[], enabled: boolean) {
  const userId = useAuthStore((state) => state.user?.id);
  const requestKey = userId && enabled ? `${userId}|${empresaIds.join(",")}` : null;
  const [state, setState] = useState<{
    key: string | null;
    contexts: Record<string, EvaV11RuntimeContext | null>;
  }>({ key: null, contexts: {} });

  useEffect(() => {
    if (!requestKey || !userId) return;
    let cancelled = false;
    const ids = requestKey.split("|")[1].split(",").filter(Boolean);
    void Promise.all(ids.map((id) => fetchEmpresaRuntimeContext(userId, id))).then((results) => {
      if (cancelled) return;
      setState({
        key: requestKey,
        contexts: Object.fromEntries(ids.map((id, index) => [id, results[index]])),
      });
    });
    return () => {
      cancelled = true;
    };
  }, [requestKey, userId]);

  if (!requestKey) return { contexts: {}, loading: false };
  return state.key === requestKey
    ? { contexts: state.contexts, loading: false }
    : { contexts: {}, loading: true };
}

/**
 * Ranking for the automatic company choice, needed only with two or more
 * companies. `rankedIds` is undefined when not needed.
 */
export function useEmpresaDefaultRanking(empresas: AvailableEmpresa[]) {
  const needed = empresas.length >= 2;
  const { contexts, loading } = useEmpresaRuntimeContexts(
    empresas.map((empresa) => empresa.id),
    needed,
  );
  if (!needed) return { rankedIds: undefined, loading: false };
  if (loading) return { rankedIds: undefined, loading: true };
  return {
    rankedIds: rankEmpresasForDefault(
      empresas.map((empresa) => ({
        id: empresa.id,
        name: empresa.name,
        score: scoreEmpresaRuntimeContext(contexts[empresa.id]),
      })),
    ),
    loading: false,
  };
}
