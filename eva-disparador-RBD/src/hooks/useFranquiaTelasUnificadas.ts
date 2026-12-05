import { useEvaV11Runtime } from "@/hooks/useEvaV11Runtime";
import { useFranquiaAcessoPorFlag } from "@/hooks/useFranquiaAcessoPorFlag";
import { useUserRole } from "@/hooks/useUserRole";
import { ehSomenteFranquia } from "@/lib/eva/franquia-acesso";
import { FLAG_FRANQUIA_TELAS } from "@/lib/eva/franquia-telas";
import { getDefaultEvaWorkContext, getStoredEvaWorkContext } from "@/lib/eva/role-surface-registry";
import { hasEvaV11Flag } from "@/lib/eva/v11/runtime";
import { useAuthStore } from "@/stores/authStore";

/**
 * Verdadeiro só para quem é da franquia (supervisora/vendedor, sem papel da Yatta) quando a flag
 * `eva.franquia_telas_unificadas` da empresa está ligada. Diretoria e quem é da Yatta ficam de fora.
 * `vendedor` = o papel ativo é vendedor (vendedor da unidade, ou quem escolheu "Atuar como" vendedor).
 */
export function useFranquiaTelasUnificadas() {
  const runtime = useEvaV11Runtime();
  const acesso = useFranquiaAcessoPorFlag(runtime.data);
  const { role, roles } = useUserRole();
  const userId = useAuthStore((state) => state.user?.id);
  const flag = hasEvaV11Flag(runtime.data, FLAG_FRANQUIA_TELAS);
  const ownerCLevel = runtime.data?.ownerCLevel === true;
  const ativo = flag && ehSomenteFranquia(roles ?? [], acesso.data, ownerCLevel);
  const contexto = getDefaultEvaWorkContext(roles, role, getStoredEvaWorkContext(userId));
  const vendedor =
    ativo &&
    (acesso.data?.papel === "vendedor"
      ? !roles?.includes("supervisor") || contexto === "seller"
      : contexto === "seller");
  return { ativo, vendedor, carregando: runtime.isLoading || (flag && acesso.isLoading) };
}
