import type { ReactNode } from "react";
import { Navigate } from "react-router-dom";
import { V11ReadModelLoading } from "@/components/eva/V11ReadModelState";
import { useAuth } from "@/hooks/useAuth";
import { useEvaV11Runtime } from "@/hooks/useEvaV11Runtime";
import { useUserRole } from "@/hooks/useUserRole";
import { getDefaultEvaWorkContext, getStoredEvaWorkContext } from "@/lib/eva/role-surface-registry";
import { isVenderModeActive } from "@/lib/eva/v11/module-access";

/**
 * Modo vendedor ativo para quem está logado, com o contexto "Atuar como" lido do mesmo lugar do
 * AppLayout (contexto guardado + padrão pelos papéis). Quem atua como supervisor fica fora.
 */
export function useVenderModeActive() {
  const runtime = useEvaV11Runtime();
  const { user } = useAuth();
  const { role, roles, loading } = useUserRole();
  const activeContext = getDefaultEvaWorkContext(roles, role, getStoredEvaWorkContext(user?.id));
  return {
    isLoading: runtime.isLoading || loading,
    active: isVenderModeActive(runtime.data, activeContext),
  };
}

/**
 * Com a flag eva.vender_v1 ligada (perfil permitido e contexto de vendedor) manda a tela antiga
 * para a nova; senão devolve a tela antiga sem mudar nada.
 */
export function VenderFlagRedirect({ to, children }: { to: string; children: ReactNode }) {
  const mode = useVenderModeActive();
  if (mode.isLoading) return <V11ReadModelLoading />;
  if (mode.active) {
    return <Navigate to={to} replace />;
  }
  return <>{children}</>;
}
