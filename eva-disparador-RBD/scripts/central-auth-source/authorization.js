const GLOBAL_ROLES = new Set(["master", "c_level", "admin"]);

const ROLE_DELEGATION = Object.freeze({
  master: new Set(["master", "c_level", "admin", "sales_manager", "franchise_manager", "supervisor", "seller", "reseller", "employee", "operator", "client"]),
  c_level: new Set(["admin", "sales_manager", "franchise_manager", "supervisor", "seller", "reseller", "employee", "operator", "client"]),
  admin: new Set(["sales_manager", "franchise_manager", "supervisor", "seller", "reseller", "employee", "operator", "client"]),
  sales_manager: new Set(["supervisor", "seller"]),
  franchise_manager: new Set(["supervisor", "seller", "employee"]),
  supervisor: new Set(["seller"]),
  reseller: new Set(["client", "operator"]),
});

const ACCESS_LEVEL_RANK = Object.freeze({ read: 1, write: 2, admin: 3 });

export function isGlobalRole(role) {
  return GLOBAL_ROLES.has(String(role || ""));
}

export function canCreateRole(actor, targetRole) {
  if (!actor?.role || !targetRole) return false;
  return ROLE_DELEGATION[actor.role]?.has(String(targetRole)) === true;
}

export function canDelegateAccessLevel(sourceLevel, requestedLevel) {
  const sourceRank = ACCESS_LEVEL_RANK[String(sourceLevel || "")] || 0;
  const requestedRank = ACCESS_LEVEL_RANK[String(requestedLevel || "")] || 0;
  return sourceRank > 0 && requestedRank > 0 && requestedRank <= sourceRank;
}

export function canAccessTargetUser(actor, target, { descendant = false } = {}) {
  if (!actor || !target) return false;
  if (isGlobalRole(actor.role)) return true;
  if (actor.id && actor.id === target.id) return true;
  if (descendant && canCreateRole(actor, target.role)) return true;
  if (actor.role !== "reseller") return false;
  return Boolean(actor.id)
    && ["client", "operator"].includes(target.role)
    && target.reseller_id === actor.id;
}
