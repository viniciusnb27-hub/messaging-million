import type { ReactNode } from "react";
import { Navigate } from "react-router-dom";
import type { PlatformModule } from "@yatta/tenant-config";
import { useTenantRuntime } from "../config/TenantRuntime";

interface RequireModulesProps {
  modules: readonly PlatformModule[];
  /** Além de todos de `modules`, exige pelo menos um destes (quando informado). */
  anyOf?: readonly PlatformModule[];
  children: ReactNode;
}

/**
 * Keeps a tenant from reaching a vertical module only by typing its URL.
 * This complements navigation visibility; it is not a substitute for server-side RLS.
 */
export function RequireModules({ modules, anyOf, children }: RequireModulesProps) {
  const { hasModule, loading, error } = useTenantRuntime();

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
    !modules.every((module) => hasModule(module)) ||
    (anyOf && anyOf.length > 0 && !anyOf.some((module) => hasModule(module)))
  ) {
    return <Navigate to="/" replace />;
  }

  return <>{children}</>;
}
