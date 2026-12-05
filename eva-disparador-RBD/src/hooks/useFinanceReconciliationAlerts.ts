import { useQuery } from "@tanstack/react-query";
import { useEvaV11Runtime } from "@/hooks/useEvaV11Runtime";
import { hasEvaV11Capability } from "@/lib/eva/v11/runtime";
import { fetchReconciliationAlerts } from "@/lib/eva/finance/reconciliation-alerts";

/**
 * Alertas abertos da conciliação (menu Financeiro e lista de divergências). Só roda para quem
 * lê o financeiro; a RPC confere de novo no banco. Atualiza a cada minuto, só leitura.
 */
export function useFinanceReconciliationAlerts() {
  const runtime = useEvaV11Runtime();
  const empresaId = runtime.data?.empresaId ?? null;
  const allowed =
    Boolean(empresaId) &&
    (hasEvaV11Capability(runtime.data, "finance.dre.read") ||
      hasEvaV11Capability(runtime.data, "finance.management.read"));
  return useQuery({
    queryKey: ["eva-finance-reconciliation-alerts", empresaId],
    enabled: allowed,
    staleTime: 30_000,
    refetchInterval: (query) => (query.state.status === "error" ? false : 60_000),
    retry: false,
    queryFn: () => fetchReconciliationAlerts(empresaId as string),
  });
}
