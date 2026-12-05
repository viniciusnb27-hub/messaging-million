import type { ReactNode } from "react";
import { Navigate, useLocation } from "react-router-dom";
import { V11ReadModelLoading } from "@/components/eva/V11ReadModelState";
import { useEvaV11Runtime } from "@/hooks/useEvaV11Runtime";
import { useUserRole, type AppRole } from "@/hooks/useUserRole";
import { getStoredEvaWorkContext } from "@/lib/eva/role-surface-registry";
import {
  resolveSupervisorActiveContext,
  resolveSupervisorRouteAccess,
  supervisorRouteFallback,
} from "@/lib/eva/supervisor-route-access";

export function SupervisorRouteGuard({
  surfaceKey,
  routePath,
  children,
}: {
  surfaceKey: string;
  routePath?: string;
  children: ReactNode;
}) {
  const location = useLocation();
  const { role, roles, loading: roleLoading } = useUserRole();
  const runtime = useEvaV11Runtime();
  const runtimeRoles = (runtime.data?.roles ?? []) as AppRole[];
  const knownRoles = [...new Set([...roles, ...runtimeRoles])];
  const resolvedRole = role ?? (runtimeRoles.includes("supervisor") ? "supervisor" : null);
  const activeContext = resolveSupervisorActiveContext(
    knownRoles,
    resolvedRole,
    getStoredEvaWorkContext(runtime.data?.userId),
  );

  if (roleLoading || runtime.isLoading) return <V11ReadModelLoading />;

  const access = resolveSupervisorRouteAccess({
    pathname: location.pathname,
    surfaceKey,
    role: resolvedRole,
    roles: knownRoles,
    activeContext,
    runtime: runtime.data,
    routePath,
  });

  if (!access.allowed) {
    return (
      <Navigate
        to={supervisorRouteFallback({
          role: resolvedRole,
          roles: knownRoles,
          activeContext,
          reason: access.reason,
        })}
        replace
      />
    );
  }

  return <>{children}</>;
}
