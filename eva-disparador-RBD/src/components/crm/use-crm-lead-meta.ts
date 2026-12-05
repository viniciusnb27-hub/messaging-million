import { useMemo } from "react";
import { useQuery } from "@tanstack/react-query";
import {
  fetchClientStatuses,
  fetchLeadAttributions,
  type LeadAttribution,
} from "@/lib/eva/lead-ownership";
import type { ClientStatus } from "@/components/eva/ds/client-status";
import type { Lead } from "./types";

/**
 * Canal, dono e status do cliente dos leads carregados. Lista e quadro leem daqui, então os
 * dois mostram sempre a mesma coisa. Uma falha aqui não esconde os leads.
 */
export function useCrmLeadMeta(leads: ReadonlyArray<Pick<Lead, "id" | "empresa_id">>) {
  const leadIds = useMemo(() => leads.map((lead) => lead.id), [leads]);
  const idsKey = leadIds.join(",");
  const empresaId = leads[0]?.empresa_id ?? null;
  const attributions = useQuery({
    queryKey: ["crm-lead-attribution", idsKey],
    enabled: leadIds.length > 0,
    staleTime: 15_000,
    retry: false,
    queryFn: () => fetchLeadAttributions(leadIds),
  });
  const statuses = useQuery({
    queryKey: ["eva-client-status", empresaId, idsKey],
    enabled: Boolean(empresaId) && leadIds.length > 0,
    staleTime: 15_000,
    retry: false,
    queryFn: () => fetchClientStatuses(empresaId as string, leadIds),
  });
  return {
    attributionOf: (leadId: string): LeadAttribution | null =>
      attributions.data?.get(leadId) ?? null,
    statusOf: (leadId: string): ClientStatus | null => statuses.data?.byClient.get(leadId) ?? null,
    statusAvailable: statuses.data?.available ?? null,
    attributionsReady: attributions.isSuccess,
    attributionsData: attributions.data,
    statusesData: statuses.data,
  };
}
