import { evaRpc, type EvaRpcResult } from "@/integrations/supabase/rpc";
import type {
  CrmLeadFilters,
  Lead,
  LeadAuditEvent,
  CrmLeadBusinessUnit,
  LeadDuplicateCandidate,
  LeadIdentity,
} from "./types";

export const EMPTY_CRM_FILTERS: CrmLeadFilters = {
  search: "",
  stageId: null,
  sellerId: null,
  lifecycleStatus: "active",
  productIds: [],
  originSource: "",
  attendantType: null,
  portfolioStatus: null,
  businessUnitIds: [],
};

export function normalizeCrmSearch(value: string) {
  return value.trim().replace(/\s+/g, " ").slice(0, 120);
}

export function toCrmSearchArgs(
  pipelineId: string | null,
  filters: CrmLeadFilters,
  limit = 1_000,
  offset = 0,
) {
  return {
    p_pipeline_id: pipelineId,
    p_search: normalizeCrmSearch(filters.search) || null,
    p_stage_id: filters.stageId,
    p_seller_id: filters.sellerId,
    p_lifecycle_status: filters.lifecycleStatus,
    p_limit: limit,
    p_offset: offset,
  };
}

export function toCrmFilteredSearchArgs(
  pipelineId: string | null,
  filters: CrmLeadFilters,
  limit = 1_000,
  after: { createdAt: string; id: string } | null = null,
) {
  return {
    p_pipeline_id: pipelineId,
    p_search: normalizeCrmSearch(filters.search) || null,
    p_stage_id: filters.stageId,
    p_seller_id: filters.sellerId,
    p_lifecycle_status: filters.lifecycleStatus,
    p_business_unit_ids: filters.businessUnitIds.length ? filters.businessUnitIds : null,
    p_routed_product_ids: filters.productIds.length ? filters.productIds : null,
    p_origin_source: filters.originSource.trim() || null,
    p_attendant_type: filters.attendantType,
    p_portfolio_status: filters.portfolioStatus,
    p_limit: limit,
    p_after_created_at: after?.createdAt ?? null,
    p_after_id: after?.id ?? null,
  };
}

function isMissingRpc(error: EvaRpcResult<unknown>["error"]) {
  return (
    error?.code === "PGRST202" ||
    error?.message?.toLocaleLowerCase("pt-BR").includes("could not find the function") === true
  );
}

export async function searchCrmLeads(
  pipelineId: string | null,
  filters: CrmLeadFilters,
  limit = 1_000,
  after: { createdAt: string; id: string } | null = null,
) {
  const result = await evaRpc(
    "crm_search_leads_filtered",
    toCrmFilteredSearchArgs(pipelineId, filters, limit, after),
  );
  if (!result.error) return (result.data ?? []) as Lead[];
  if (isMissingRpc(result.error)) {
    throw new Error("Os filtros globais do CRM dependem da migration crm_search_leads_filtered.");
  }
  throw new Error(result.error.message);
}

function listOrEmptyWhenMissing<T>(result: EvaRpcResult<unknown>) {
  if (!result.error) return (result.data ?? []) as T[];
  if (isMissingRpc(result.error)) return [];
  throw new Error(result.error.message);
}

export async function getCrmLeadBusinessUnits() {
  return listOrEmptyWhenMissing<CrmLeadBusinessUnit>(
    await evaRpc("crm_get_lead_business_unit_options", {}),
  );
}

export async function getCrmLeadHistory(leadId: string) {
  const [timeline, identities, duplicates] = await Promise.all([
    evaRpc("crm_get_lead_timeline", { p_lead_id: leadId, p_limit: 100 }).then((result) =>
      listOrEmptyWhenMissing<LeadAuditEvent>(result),
    ),
    evaRpc("crm_get_lead_identities", { p_lead_id: leadId }).then((result) =>
      listOrEmptyWhenMissing<LeadIdentity>(result),
    ),
    evaRpc("crm_find_lead_duplicates", { p_lead_id: leadId }).then((result) =>
      listOrEmptyWhenMissing<LeadDuplicateCandidate>(result),
    ),
  ]);

  return { timeline, identities, duplicates };
}
