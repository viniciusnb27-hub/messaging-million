import { academyProductId, type AcademyAccess, type AcademyRole, type CentralProductGrant, type CentralSession } from "@/lib/auth/central-types";

const validAcademyRoles = new Set<AcademyRole>(["seller", "manager", "admin", "root_admin"]);

function asBoolean(value: unknown, fallback = false) {
  return typeof value === "boolean" ? value : fallback;
}

function asStringArray(value: unknown) {
  return Array.isArray(value) ? value.filter((item): item is string => typeof item === "string" && item.length > 0) : [];
}

function roleFromGrant(grant: CentralProductGrant): AcademyRole {
  const moduleRole = grant.modules?.academyRole;
  if (typeof moduleRole === "string" && validAcademyRoles.has(moduleRole as AcademyRole)) {
    return moduleRole as AcademyRole;
  }
  if (grant.accessLevel === "admin") return "admin";
  if (grant.accessLevel === "write") return "manager";
  return "seller";
}

export function getAcademyGrant(session: CentralSession, productId = academyProductId) {
  return session.products.find((product) => product.id === productId) ?? null;
}

export function mapGrantToAcademyAccess(grant: CentralProductGrant): AcademyAccess {
  const role = grant.modules?.academyRoot === true ? "root_admin" : roleFromGrant(grant);
  return {
    role,
    canManageUsers: asBoolean(grant.modules?.canManageUsers, role === "admin" || role === "root_admin"),
    canAccessAdmin: asBoolean(grant.modules?.canAccessAdmin, role === "admin" || role === "manager" || role === "root_admin"),
    isRootAdmin: role === "root_admin",
    trainingTracks: asStringArray(grant.modules?.trainingTracks),
    leadAccessPolicy: typeof grant.constraints?.leadAccessPolicy === "string" ? grant.constraints.leadAccessPolicy : "score_based",
    grant,
  };
}

export function getAcademyAccess(session: CentralSession, productId = academyProductId) {
  const grant = getAcademyGrant(session, productId);
  return grant ? mapGrantToAcademyAccess(grant) : null;
}
