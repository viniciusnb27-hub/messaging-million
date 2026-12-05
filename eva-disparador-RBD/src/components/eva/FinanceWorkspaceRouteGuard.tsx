import { Navigate } from "react-router-dom";
import { useEvaV11Runtime } from "@/hooks/useEvaV11Runtime";
import {
  canAccessFinanceWorkspaceRoute,
  type FinanceWorkspaceRouteKey,
} from "@/lib/eva/v11/finance-workspace";
import { V11ReadModelLoading } from "@/components/eva/V11ReadModelState";

/**
 * Makes deep links obey the same capability + flag pair as the V11 sidebar.
 * Database RLS and financial RPCs remain the authorization authority.
 */
export function FinanceWorkspaceRouteGuard({
  routeKey,
  children,
}: {
  routeKey: FinanceWorkspaceRouteKey;
  children: React.ReactNode;
}) {
  const runtime = useEvaV11Runtime();

  if (runtime.isLoading) return <V11ReadModelLoading />;
  if (!canAccessFinanceWorkspaceRoute(runtime.data, routeKey)) {
    return <Navigate to="/dashboard" replace />;
  }

  return <>{children}</>;
}
