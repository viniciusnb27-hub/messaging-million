import type { ReactNode } from "react";
import { Navigate } from "react-router-dom";
import type { PlatformModule } from "@yatta/tenant-config";
import { useTenantRuntime } from "../config/TenantRuntime";
import { isPlanCompany } from "../lib/portfolio-profile";

interface RequirePlanCompanyProps {
  /** Módulos que também precisam estar ligados (opcional). */
  modules?: readonly PlatformModule[];
  children: ReactNode;
}

/**
 * Rotas da empresa de planos (Cruzeiro do Sul): só abrem com o produto
 * CRUZEIRO_LIFE ou os módulos funeral_assistance ou telemedicine. Mesmo
 * comportamento do RequireModules: quem não é empresa de planos volta ao
 * Início. Complementa o menu; não substitui a checagem do banco.
 */
export function RequirePlanCompany({ modules = [], children }: RequirePlanCompanyProps) {
  const { tenant, hasModule, loading, error } = useTenantRuntime();

  if (error) {
    return (
      <div className="public-page" role="alert">
        Não foi possível confirmar os módulos habilitados. O acesso foi bloqueado por segurança.
      </div>
    );
  }

  if (loading) {
    return <div className="public-page">Carregando configuração da organização…</div>;
  }

  if (
    !isPlanCompany(hasModule, tenant.product.commercialProductCode) ||
    !modules.every((module) => hasModule(module))
  ) {
    return <Navigate to="/" replace />;
  }

  return <>{children}</>;
}
