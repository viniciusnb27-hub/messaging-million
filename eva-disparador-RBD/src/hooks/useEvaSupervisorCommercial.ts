import { useEvaV11Runtime } from "@/hooks/useEvaV11Runtime";
import { useEvaV11ReadModel } from "@/lib/eva/v11/api";
import { currentMonthRange } from "@/lib/eva/v11/format";
import {
  normalizeEvaSupervisorCommercialSummary,
  normalizeEvaSupervisorCustomerList,
} from "@/lib/eva/v11/supervisor-commercial";

export function useEvaSupervisorCommercialSummary() {
  const runtime = useEvaV11Runtime();
  const empresaId = runtime.data?.empresaId;
  const query = useEvaV11ReadModel<unknown>({
    name: "eva_supervisor_commercial_summary",
    args: {
      p_empresa_id: empresaId,
      p_period_month: currentMonthRange().start,
    },
    enabled: Boolean(empresaId),
    staleTime: 30_000,
    refetchInterval: 30_000,
    queryOptions: { retry: false },
  });

  return {
    ...query,
    data: query.data ? normalizeEvaSupervisorCommercialSummary(query.data) : undefined,
    isLoading: runtime.isLoading || query.isLoading,
    isError: runtime.isError || query.isError,
    error: runtime.error ?? query.error,
  };
}

export function useEvaSupervisorCustomerList(limit = 100) {
  const runtime = useEvaV11Runtime();
  const empresaId = runtime.data?.empresaId;
  const query = useEvaV11ReadModel<unknown>({
    name: "eva_supervisor_customer_list",
    args: {
      p_empresa_id: empresaId,
      p_limit: limit,
      p_cursor: null,
    },
    enabled: Boolean(empresaId),
    staleTime: 30_000,
    queryOptions: { retry: false },
  });

  return {
    ...query,
    data: query.data ? normalizeEvaSupervisorCustomerList(query.data) : undefined,
    isLoading: runtime.isLoading || query.isLoading,
    isError: runtime.isError || query.isError,
    error: runtime.error ?? query.error,
  };
}
