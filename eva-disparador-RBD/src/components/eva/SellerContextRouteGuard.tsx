import { Navigate } from "react-router-dom";
import { useUserRole } from "@/hooks/useUserRole";
import { useAuthStore } from "@/stores/authStore";
import { getDefaultEvaWorkContext, getStoredEvaWorkContext } from "@/lib/eva/role-surface-registry";
import { V11ReadModelLoading } from "@/components/eva/V11ReadModelState";

/** Protects non-CRM routes while a dual-role operator acts as a seller. */
export function SellerContextRouteGuard({ children }: { children: React.ReactNode }) {
  const userId = useAuthStore((state) => state.user?.id);
  const { role, roles, loading } = useUserRole();
  const activeContext = getDefaultEvaWorkContext(roles, role, getStoredEvaWorkContext(userId));

  if (loading) return <V11ReadModelLoading />;
  if (activeContext === "seller") return <Navigate to="/crm/meu-dia" replace />;
  return <>{children}</>;
}
