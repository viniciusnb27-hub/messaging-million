import { useQuery } from "@tanstack/react-query";
import { createRpcCaller } from "@/lib/eva/rpc";
import type { EdenFinancialHealthBrief } from "@/lib/eden/types";
import type { FinancialScenarioCode } from "@/lib/eva/financial-intelligence";

const rpc = createRpcCaller("eva_financial_rpc_failed");

export function useFinancialHealthBrief(input: {
  empresaId?: string | null;
  productKey: string | null;
  scenario: FinancialScenarioCode;
  periodMonth: string;
}) {
  return useQuery<EdenFinancialHealthBrief>({
    queryKey: input.empresaId
      ? [
          "eva-financial-health",
          input.empresaId,
          input.productKey ?? "consolidated",
          input.scenario,
          input.periodMonth,
        ]
      : ["eva-financial-health", "disabled"],
    enabled: Boolean(input.empresaId),
    staleTime: 10_000,
    queryFn: () =>
      rpc<EdenFinancialHealthBrief>("eva_financial_health_brief", {
        p_empresa_id: input.empresaId,
        p_product_key: input.productKey,
        p_scenario_code: input.scenario,
        p_period_month: input.periodMonth,
      }),
  });
}
