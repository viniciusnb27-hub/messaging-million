import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { useTenantRuntime } from "../../config/TenantRuntime";
import { resolveOrganizationId } from "../../lib/payment-settings";
import {
  fetchCollectionCadence,
  saveCollectionCadence,
  type CollectionCadenceConfig,
} from "./collection-cadence-api";

export function collectionCadenceQueryKey(tenantSlug: string) {
  return ["collection-cadence", tenantSlug] as const;
}

export function useCollectionCadence() {
  const { tenant } = useTenantRuntime();
  return useQuery({
    queryKey: collectionCadenceQueryKey(tenant.slug),
    queryFn: async () => fetchCollectionCadence(await resolveOrganizationId(tenant.slug)),
  });
}

/** `includeSteps: false` grava só o funcionamento (empresa de planos). */
export function useSaveCollectionCadence(options: { includeSteps?: boolean } = {}) {
  const { tenant } = useTenantRuntime();
  const queryClient = useQueryClient();
  return useMutation({
    mutationFn: (config: CollectionCadenceConfig) => saveCollectionCadence(config, options),
    onSuccess: (saved) => queryClient.setQueryData(collectionCadenceQueryKey(tenant.slug), saved),
  });
}
