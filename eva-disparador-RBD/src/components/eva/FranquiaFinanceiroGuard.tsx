import type { ReactNode } from "react";
import { Navigate, useLocation } from "react-router-dom";
import { V11ReadModelLoading } from "@/components/eva/V11ReadModelState";
import { useFranquiaAcesso } from "@/hooks/useFranquiaAcesso";
import { destinoDaFranquia, rotaYattaBloqueadaParaFranquia } from "@/lib/eva/franquia-acesso";

/**
 * Segurança (Trem 47 / F8): quem é só de franquia não entra no Financeiro da Yatta.
 * Vale só para /financeiro e subrotas; /franquia/financeiro (o da própria unidade)
 * passa direto. Espelho de tela: RLS/RPC continuam sendo a autoridade.
 */
export function FranquiaFinanceiroGuard({
  roles,
  ownerCLevel,
  carregando = false,
  children,
}: {
  roles: readonly string[];
  ownerCLevel: boolean;
  /** Papéis ainda carregando: não mostra o Financeiro antes de saber quem é. */
  carregando?: boolean;
  children: ReactNode;
}) {
  const location = useLocation();
  const franquia = useFranquiaAcesso();
  const naAreaYatta =
    location.pathname === "/financeiro" || location.pathname.startsWith("/financeiro/");
  if (naAreaYatta) {
    if (carregando) return <V11ReadModelLoading />;
    if (rotaYattaBloqueadaParaFranquia(location.pathname, roles, franquia.acesso, ownerCLevel)) {
      return <Navigate to={destinoDaFranquia(roles, franquia.acesso)} replace />;
    }
    if (franquia.loading && (roles.includes("seller") || roles.includes("supervisor"))) {
      return <V11ReadModelLoading />;
    }
  }
  return <>{children}</>;
}
