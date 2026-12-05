import type { Seller } from "@/lib/types";
import { academyProductId } from "@/lib/auth/central-types";

export function academyRoleToCentralGrant(role: Seller["role"]) {
  return {
    productId: academyProductId,
    accessLevel: role === "admin" || role === "root_admin" ? "admin" : role === "manager" ? "write" : "read",
    modules: {
      academyRole: role,
      academyRoot: role === "root_admin",
      canManageUsers: role === "admin" || role === "root_admin",
      canAccessAdmin: role === "admin" || role === "manager" || role === "root_admin",
      trainingTracks: ["mobimedical"],
    },
    constraints: {
      leadAccessPolicy: "score_based",
    },
  };
}
