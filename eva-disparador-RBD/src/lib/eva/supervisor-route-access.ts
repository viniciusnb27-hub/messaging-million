import type { AppRole } from "@/hooks/useUserRole";
import {
  EVA_ROLE_SURFACE_REGISTRY,
  canAccessEvaRoleSurface,
  getDefaultEvaWorkContext,
  getEvaRoleSurfaceHome,
  getEvaRoleSurface,
  type EvaRoleSurface,
  type EvaWorkContext,
} from "@/lib/eva/role-surface-registry";
import type { EvaV11RuntimeContext } from "@/lib/eva/v11/runtime";

export type SupervisorRouteAccessReason =
  | "allowed"
  | "unknown_surface"
  | "path_mismatch"
  | "role_denied"
  | "context_denied"
  | "capability_denied";

export type SupervisorRouteAccess = {
  allowed: boolean;
  reason: SupervisorRouteAccessReason;
  surface: EvaRoleSurface | null;
  activeContext: EvaWorkContext | null;
};

export function resolveSupervisorActiveContext(
  roles: readonly AppRole[],
  role: AppRole | null,
  storedContext?: string | null,
) {
  return getDefaultEvaWorkContext(roles, role, storedContext);
}

function matchesSurfacePath(pathname: string, routePath: string) {
  return pathname === routePath || pathname.startsWith(`${routePath}/`);
}

/**
 * Client-side direct-link gate for the supervisor experience. Backend RLS and
 * read-model authorities remain responsible for the data scope.
 */
export function resolveSupervisorRouteAccess({
  pathname,
  surfaceKey,
  role,
  roles,
  activeContext,
  runtime,
  routePath,
}: {
  pathname: string;
  surfaceKey: string;
  role: AppRole | null;
  roles: readonly AppRole[];
  activeContext: EvaWorkContext | null;
  runtime: EvaV11RuntimeContext | null | undefined;
  routePath?: string;
}): SupervisorRouteAccess {
  const surface = getEvaRoleSurface(surfaceKey);
  if (!surface) {
    return { allowed: false, reason: "unknown_surface", surface: null, activeContext };
  }
  if (
    surface.experience !== "supervisor" ||
    !matchesSurfacePath(pathname, routePath ?? surface.route)
  ) {
    return { allowed: false, reason: "path_mismatch", surface, activeContext };
  }

  const hasSupervisorRole = roles.includes("supervisor") || role === "supervisor";
  if (!hasSupervisorRole) {
    return { allowed: false, reason: "role_denied", surface, activeContext };
  }
  if (activeContext !== "supervisor") {
    return { allowed: false, reason: "context_denied", surface, activeContext };
  }
  if (!canAccessEvaRoleSurface(surface, runtime)) {
    return { allowed: false, reason: "capability_denied", surface, activeContext };
  }

  return { allowed: true, reason: "allowed", surface, activeContext };
}

// Rotas fora das superfícies de papel que o supervisor ainda usa: a raiz (redireciona pelo
// papel), a troca de operação, a Academy do aprendiz (módulo V11 /academy; a administrativa,
// /gestao/academy, continua fechada) e o link antigo de Finanças Pessoas
// (RoleAwareFinancePeopleRoute devolve o supervisor para a própria superfície).
const SUPERVISOR_SHARED_PATHS = ["/", "/selecionar-operacao", "/settings"] as const;
const SUPERVISOR_SHARED_PREFIXES = ["/academy", "/financeiro/pessoas"] as const;

/**
 * GES-07: o supervisor (papel principal) só abre as superfícies dos papéis que tem
 * (/supervisao/*, e as de vendedora se também for vendedora). Telas da empresa inteira
 * (/crm, /campaigns, /reports, /financeiro…) voltam para a home da superfície. O RLS e as
 * RPCs continuam sendo a autoridade do dado; isto só fecha o atalho pela URL.
 */
export function isSupervisorAllowedPath(pathname: string, roles: readonly AppRole[]) {
  if ((SUPERVISOR_SHARED_PATHS as readonly string[]).includes(pathname)) return true;
  if (SUPERVISOR_SHARED_PREFIXES.some((prefix) => matchesSurfacePath(pathname, prefix))) {
    return true;
  }
  return EVA_ROLE_SURFACE_REGISTRY.some(
    (surface) =>
      surface.roles.some((surfaceRole) => roles.includes(surfaceRole)) &&
      matchesSurfacePath(pathname, surface.route),
  );
}

export function supervisorHomePath(roles: readonly AppRole[], storedContext?: string | null) {
  const context = resolveSupervisorActiveContext(roles, "supervisor", storedContext);
  return getEvaRoleSurfaceHome(roles, "supervisor", context);
}

export function supervisorRouteFallback({
  role,
  roles,
  activeContext,
  reason,
}: {
  role: AppRole | null;
  roles: readonly AppRole[];
  activeContext: EvaWorkContext | null;
  reason: SupervisorRouteAccessReason;
}) {
  if (
    roles.includes("c_level") ||
    roles.includes("admin") ||
    role === "c_level" ||
    role === "admin"
  ) {
    return "/dashboard";
  }
  if (activeContext === "seller" || roles.includes("seller") || role === "seller") {
    return "/crm/meu-dia";
  }
  return reason === "capability_denied" ? "/dashboard/operacional" : "/crm";
}
