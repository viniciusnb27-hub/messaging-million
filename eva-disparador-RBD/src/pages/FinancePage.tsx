import { useSearchParams } from "react-router-dom";
import { useUserRole } from "@/hooks/useUserRole";
import FinanceOverviewV11Page from "@/pages/v11/finance-workspace/FinanceOverviewV11Page";
import FinancePeopleV11Page from "@/pages/v11/finance-workspace/FinancePeopleV11Page";
import { FinanceWorkspaceRouteGuard } from "@/components/eva/FinanceWorkspaceRouteGuard";
import { ReconciliationAlertsPanel } from "@/components/eva/finance/ReconciliationAlertsPanel";
import { V11ReadModelLoading } from "@/components/eva/V11ReadModelState";

/** Compatibility entrypoint for the unified EVA financial workspace. */
export default function FinancePage() {
  const { role, loading } = useUserRole();
  const [params] = useSearchParams();
  const showDivergences = params.get("divergencias") === "1";

  if (loading) return <V11ReadModelLoading />;
  if (role === "seller" || role === "supervisor") {
    return (
      <FinanceWorkspaceRouteGuard routeKey="finance.people">
        <FinancePeopleV11Page />
      </FinanceWorkspaceRouteGuard>
    );
  }

  return (
    <FinanceWorkspaceRouteGuard routeKey="finance.management">
      {showDivergences ? (
        <div className="mb-4">
          <ReconciliationAlertsPanel />
        </div>
      ) : null}
      <FinanceOverviewV11Page />
    </FinanceWorkspaceRouteGuard>
  );
}
