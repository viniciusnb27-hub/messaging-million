import type { ReactNode } from "react";
import { Navigate } from "react-router-dom";
import { V11ReadModelLoading } from "@/components/eva/V11ReadModelState";
import { useFranquiaTelasUnificadas } from "@/hooks/useFranquiaTelasUnificadas";

/**
 * Tela da franquia que virou parte de outra (flag eva.franquia_telas_unificadas): quem é da
 * franquia vai direto para a tela única; os demais continuam na tela de sempre.
 */
export function FranquiaTelaUnificada({ para, children }: { para: string; children: ReactNode }) {
  const franquia = useFranquiaTelasUnificadas();
  if (franquia.carregando) return <V11ReadModelLoading />;
  if (franquia.ativo) return <Navigate to={para} replace />;
  return <>{children}</>;
}
