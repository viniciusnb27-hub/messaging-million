import type { ReactNode } from "react";
import { Navigate } from "react-router-dom";
import { useEvaV11Runtime } from "@/hooks/useEvaV11Runtime";
import { resolveLegacyFinancePeopleRedirect } from "@/lib/eva/v11/workspace-routing";

/**
 * Preserves Finance Pessoas for its authorized audience while recovering
 * seller/supervisor sessions that restore this legacy deep link after login.
 */
export function RoleAwareFinancePeopleRoute({ children }: { children: ReactNode }) {
  const runtime = useEvaV11Runtime();
  const redirect = resolveLegacyFinancePeopleRedirect(runtime.data);

  return redirect ? <Navigate to={redirect} replace /> : <>{children}</>;
}
