import { useQuery } from "@tanstack/react-query";
import { createRpcCaller } from "@/lib/eva/rpc";

const readRpc = createRpcCaller("eva_crm_intelligence_rpc_failed");

export type EvaShadowObservation = {
  source: string;
  status: "AVAILABLE" | "UNAVAILABLE" | "UNKNOWN";
  freshnessAt?: string | null;
  value?: Record<string, unknown> | null;
  unavailableReason?: string | null;
  externalEffects: false;
};

export type EvaCustomer360CurrentMoment = {
  snapshotClass: "EVA_CUSTOMER360_CURRENT_MOMENT";
  mode: "SHADOW_READ_ONLY";
  generatedAt: string;
  currentMoment: Record<string, EvaShadowObservation>;
  externalEffects: false;
};

export type EvaCrmControlTower = {
  snapshotClass: "EVA_CRM_CONTROL_TOWER";
  mode: "SHADOW_READ_ONLY";
  generatedAt: string;
  sources: Record<string, EvaShadowObservation>;
  externalEffects: false;
};

export type EvaNextBestActionProposal = {
  proposalId: string;
  proposalType: string;
  customerId?: string | null;
  reason: string;
  priority: "LOW" | "NORMAL" | "HIGH" | "CRITICAL";
  deadline?: string | null;
  ownerUserId?: string | null;
  confidence: string;
  source: { authority: string; sourceId: string };
  policyState: string;
  mode: "SHADOW_READ_ONLY";
  externalEffects: false;
};

export type EvaNextBestActions = {
  snapshotClass: "EVA_NEXT_BEST_ACTION_PROPOSALS";
  mode: "SHADOW_READ_ONLY";
  generatedAt: string;
  proposals: EvaNextBestActionProposal[];
  mutationPolicy: "COMMAND_BUS_AND_HUMAN_POLICY_REQUIRED";
  externalEffects: false;
};

export function useEvaCustomer360CurrentMoment(
  empresaId?: string | null,
  customerId?: string | null,
) {
  return useQuery<EvaCustomer360CurrentMoment>({
    queryKey: ["eva-customer-360-current-moment", empresaId, customerId],
    enabled: Boolean(empresaId && customerId),
    staleTime: 15_000,
    queryFn: async () =>
      (await readRpc("eva_customer_360_current_moment", {
        p_empresa_id: empresaId ?? null,
        p_customer_id: customerId ?? null,
      })) as EvaCustomer360CurrentMoment,
  });
}

export function useEvaCrmControlTower(empresaId?: string | null) {
  return useQuery<EvaCrmControlTower>({
    queryKey: ["eva-crm-control-tower", empresaId],
    enabled: Boolean(empresaId),
    staleTime: 15_000,
    queryFn: async () =>
      (await readRpc("eva_crm_control_tower_snapshot", {
        p_empresa_id: empresaId ?? null,
        p_limit: 50,
      })) as EvaCrmControlTower,
  });
}

export function useEvaNextBestActions(empresaId?: string | null, customerId?: string | null) {
  return useQuery<EvaNextBestActions>({
    queryKey: ["eva-next-best-actions", empresaId, customerId],
    enabled: Boolean(empresaId),
    staleTime: 15_000,
    queryFn: async () =>
      (await readRpc("eva_next_best_action_proposals", {
        p_empresa_id: empresaId ?? null,
        p_customer_id: customerId ?? null,
        p_limit: 50,
      })) as EvaNextBestActions,
  });
}
