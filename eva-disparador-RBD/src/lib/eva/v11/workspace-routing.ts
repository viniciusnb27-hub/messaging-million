import type { AppRole } from "@/hooks/useUserRole";
import {
  hasEvaV11Capability,
  hasEvaV11Flag,
  type EvaV11RuntimeContext,
} from "@/lib/eva/v11/runtime";
import { hasExecutiveShellAccess } from "@/lib/eva/c-level-spaces";
import {
  canAccessEvaRoleSurface,
  getEvaRoleSurface,
  type EvaWorkContext,
} from "@/lib/eva/role-surface-registry";

type PostLoginRouteInput = {
  role: AppRole | null;
  isCLevel: boolean;
  context: EvaV11RuntimeContext | null | undefined;
  activeContext?: EvaWorkContext | null;
};

/** Client routing is a convenience only; server-side RLS/RPC capability checks stay authoritative. */
export function resolveEvaPostLoginPath({
  role,
  isCLevel,
  context,
  activeContext,
}: PostLoginRouteInput) {
  if (role === "client") return "/cliente/saude";

  const runtimeRoles = new Set(context?.roles ?? []);
  const hasSellerRole = role === "seller" || runtimeRoles.has("seller");
  const hasSupervisorRole = role === "supervisor" || runtimeRoles.has("supervisor");
  const canUseSellerWorkspace =
    hasSellerRole && canAccessEvaRoleSurface(getEvaRoleSurface("seller.day"), context);
  const canUseSupervisorWorkspace =
    hasSupervisorRole && canAccessEvaRoleSurface(getEvaRoleSurface("supervisor.home"), context);
  const canUseFranchise =
    hasEvaV11Flag(context, "eva.franchise_workspace") &&
    hasEvaV11Capability(context, "franchise.own.read");
  const canUseOperations = hasEvaV11Capability(context, "org.read");

  // Client routing is not authority. Owner-only routes and mutations still
  // require their server-confirmed owner decision.
  if (isCLevel && hasExecutiveShellAccess(role, context)) return "/dashboard";
  if (role === "franchise_manager" && canUseFranchise) return "/franquia";
  if (activeContext === "seller" && canUseSellerWorkspace) return "/crm/meu-dia";
  if (activeContext === "supervisor" && canUseSupervisorWorkspace) return "/supervisao";
  if (role === "seller" && canUseSellerWorkspace) return "/crm/meu-dia";
  if (role === "supervisor" && canUseSupervisorWorkspace) return "/supervisao";
  if (role === "sales_manager" && canUseOperations) return "/operacao";
  if (canUseSellerWorkspace) return "/crm/meu-dia";
  return "/crm";
}

/**
 * Legacy sessions can restore /financeiro/pessoas even after their role home
 * moved. Finance remains intact unless the runtime proves a role surface.
 */
export function resolveLegacyFinancePeopleRedirect(
  context: EvaV11RuntimeContext | null | undefined,
) {
  const roles = new Set(context?.roles ?? []);
  const role = roles.has("supervisor") ? "supervisor" : roles.has("seller") ? "seller" : null;
  const destination = resolveEvaPostLoginPath({ role, isCLevel: false, context });

  return destination === "/crm/meu-dia" || destination === "/supervisao" ? destination : null;
}
