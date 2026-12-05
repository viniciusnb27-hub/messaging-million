import { supabase } from "@/integrations/supabase/client";
import { evaRpc } from "@/integrations/supabase/rpc";
import { isClientStatus, type ClientStatus } from "@/components/eva/ds/client-status";

// Dono, canal, repasse, comissão e centro de custo de cada lead/cliente
// (20261026220000, public.eva_lead_attribution, derivada por gatilho e lida com a
// RLS de crm_leads) e o status único do cliente (public.eva_client_status, migration
// 20261026200000). A lista, o rótulo e a cor dos status vivem em ds/client-status.ts.

export const LEAD_CHANNELS = [
  "ANUNCIO_META",
  "ANUNCIO_GOOGLE",
  "SITE",
  "LANDING",
  "REDES",
  "WHATSAPP",
  "INDICACAO",
  "IMPORTACAO_LSX",
  "VENDEDOR",
  "REVENDA",
  "FRANQUIA",
  "NAO_INFORMADO",
] as const;
export type LeadChannel = (typeof LEAD_CHANNELS)[number];

export const CHANNEL_LABELS: Record<LeadChannel, string> = {
  ANUNCIO_META: "Anúncio Meta",
  ANUNCIO_GOOGLE: "Anúncio Google",
  SITE: "Site",
  LANDING: "Landing page",
  REDES: "Redes sociais",
  WHATSAPP: "WhatsApp",
  INDICACAO: "Indicação",
  IMPORTACAO_LSX: "Importação LSX",
  VENDEDOR: "Vendedor",
  REVENDA: "Revenda",
  FRANQUIA: "Franquia",
  NAO_INFORMADO: "Não informado",
};

export const OWNER_KINDS = ["EVA_INTERNO", "VENDEDOR", "REVENDA", "FRANQUIA"] as const;
export type LeadOwnerKind = (typeof OWNER_KINDS)[number];

export const OWNER_KIND_LABELS: Record<LeadOwnerKind, string> = {
  EVA_INTERNO: "Eva (interno)",
  VENDEDOR: "Vendedor",
  REVENDA: "Revenda",
  FRANQUIA: "Franquia",
};

const COMMISSION_RULE_LABELS: Record<string, string> = {
  SEM_COMISSAO: "Sem comissão (canal próprio)",
  VENDEDOR_PLANO: "Comissão do vendedor (plano)",
  REVENDA_30_LIQUIDO: "Revenda: 30% de (recebido − imposto − custo LSX)",
  FRANQUIA_REPASSE: "Franquia: repasse da unidade",
};

export type LeadAttribution = {
  channel: LeadChannel;
  utm_source: string | null;
  utm_medium: string | null;
  utm_campaign: string | null;
  utm_content: string | null;
  utm_term: string | null;
  campaign_id: string | null;
  owner_kind: LeadOwnerKind;
  owner_id: string | null;
  owner: string;
  owner_label: string | null;
  generates_commission: boolean;
  commission_beneficiary: string | null;
  commission_rule: string;
  cost_center_code: string;
  cost_center_id: string | null;
  cost_center_name: string | null;
};

export const LEAD_ATTRIBUTION_COLUMNS =
  "channel,utm_source,utm_medium,utm_campaign,utm_content,utm_term,campaign_id,owner_kind,owner_id,owner,owner_label,generates_commission,commission_beneficiary,commission_rule,cost_center_code,cost_center_id,cost_center_name";

export type LeadOwnershipFilters = {
  status: ClientStatus | "";
  channel: LeadChannel | "";
  ownerKind: LeadOwnerKind | "";
  ownerId: string;
  costCenter: string;
};

export const EMPTY_LEAD_OWNERSHIP_FILTERS: LeadOwnershipFilters = {
  status: "",
  channel: "",
  ownerKind: "",
  ownerId: "",
  costCenter: "",
};

export function hasAttributionFilter(filters: LeadOwnershipFilters) {
  return Boolean(
    filters.channel || filters.ownerKind || filters.ownerId || filters.costCenter.trim(),
  );
}

type FilterableRequest<T> = {
  eq(column: string, value: unknown): T;
  ilike(column: string, pattern: string): T;
};

export function applyLeadAttributionFilters<T extends FilterableRequest<T>>(
  request: T,
  filters: LeadOwnershipFilters,
): T {
  let next = request;
  if (filters.channel) next = next.eq("channel", filters.channel);
  if (filters.ownerKind) next = next.eq("owner_kind", filters.ownerKind);
  if (filters.ownerId) next = next.eq("owner_id", filters.ownerId);
  const costCenter = filters.costCenter.trim().replace(/[%_,()*]/g, "");
  if (costCenter) next = next.ilike("cost_center_code", `%${costCenter}%`);
  return next;
}

/** PostgREST returns a one-to-one embed as an object (or a one-item array on old clients). */
export function readLeadAttribution(value: unknown): LeadAttribution | null {
  const row = Array.isArray(value) ? value[0] : value;
  if (!row || typeof row !== "object") return null;
  const record = row as Partial<LeadAttribution>;
  return typeof record.owner === "string" && typeof record.channel === "string"
    ? (record as LeadAttribution)
    : null;
}

export function describeLeadOwner(attribution: LeadAttribution | null) {
  if (!attribution) return "—";
  const kind = OWNER_KIND_LABELS[attribution.owner_kind] ?? attribution.owner_kind;
  if (attribution.owner_kind === "EVA_INTERNO") return kind;
  return attribution.owner_label ? `${kind}: ${attribution.owner_label}` : kind;
}

export function describeCommission(attribution: LeadAttribution | null) {
  if (!attribution) return "—";
  if (!attribution.generates_commission) return COMMISSION_RULE_LABELS.SEM_COMISSAO;
  const rule = COMMISSION_RULE_LABELS[attribution.commission_rule] ?? attribution.commission_rule;
  return attribution.owner_label ? `${rule} · para ${attribution.owner_label}` : rule;
}

export function describeChannel(attribution: LeadAttribution | null) {
  if (!attribution) return "—";
  const label = CHANNEL_LABELS[attribution.channel] ?? attribution.channel;
  return attribution.utm_campaign ? `${label} · ${attribution.utm_campaign}` : label;
}

export function describeCostCenter(attribution: LeadAttribution | null) {
  if (!attribution) return "—";
  return attribution.cost_center_name
    ? `${attribution.cost_center_name} (${attribution.cost_center_code})`
    : attribution.cost_center_code;
}

export type ClientStatusRow = { client_id: string; status: ClientStatus };
export type ClientStatusLookup = { available: boolean; byClient: Map<string, ClientStatus> };

/** A missing function (not yet migrated) means "status unavailable", never an error. */
export function isMissingFunctionError(error: unknown) {
  if (!error || typeof error !== "object") return false;
  const { code, message } = error as { code?: unknown; message?: unknown };
  return (
    code === "PGRST202" ||
    code === "42883" ||
    (typeof message === "string" && /could not find the function/i.test(message))
  );
}

export function parseClientStatusRows(data: unknown): Map<string, ClientStatus> {
  const byClient = new Map<string, ClientStatus>();
  if (!Array.isArray(data)) return byClient;
  for (const row of data) {
    const { client_id: clientId, status } = (row ?? {}) as Record<string, unknown>;
    if (typeof clientId === "string" && isClientStatus(status)) byClient.set(clientId, status);
  }
  return byClient;
}

export async function fetchClientStatuses(
  empresaId: string,
  clientIds: string[] | null,
): Promise<ClientStatusLookup> {
  const { data, error } = await evaRpc("eva_client_status", {
    p_empresa: empresaId,
    p_client_ids: clientIds,
  });
  if (error) {
    if (isMissingFunctionError(error)) return { available: false, byClient: new Map() };
    throw new Error("Não foi possível carregar o status dos clientes.");
  }
  return { available: true, byClient: parseClientStatusRows(data) };
}

/** Status filter: the ids with that status (capped so the request URL stays short). */
export const STATUS_FILTER_ID_LIMIT = 500;

export function idsWithStatus(lookup: ClientStatusLookup, status: ClientStatus) {
  return capStatusIds(
    [...lookup.byClient].filter(([, value]) => value === status).map(([clientId]) => clientId),
  );
}

/** Clientes de verdade: quem tem plano, cortesia ou degustação. OPORTUNIDADE é só lead abordável. */
export function idsOfClients(lookup: ClientStatusLookup) {
  return capStatusIds(
    [...lookup.byClient]
      .filter(([, value]) => value !== "OPORTUNIDADE")
      .map(([clientId]) => clientId),
  );
}

function capStatusIds(ids: string[]) {
  return {
    ids: ids.slice(0, STATUS_FILTER_ID_LIMIT),
    truncated: ids.length > STATUS_FILTER_ID_LIMIT,
  };
}

const attributionTable = supabase as unknown as {
  from(name: string): {
    select(columns: string): {
      in(column: string, values: string[]): Promise<{ data: unknown; error: unknown }>;
    };
  };
};

interface AttributionFilterRequest
  extends
    FilterableRequest<AttributionFilterRequest>,
    PromiseLike<{ data: unknown; error: unknown }> {
  limit(count: number): AttributionFilterRequest;
}
const attributionFilterTable = supabase as unknown as {
  from(name: string): {
    select(columns: string): { eq(column: string, value: unknown): AttributionFilterRequest };
  };
};

/**
 * Ids dos leads que batem com os filtros de dono/canal/centro de custo.
 * eva_lead_attribution não tem FK para crm_leads (de propósito), então o PostgREST não aceita
 * o embed (400); o filtro é feito aqui e a carteira usa `.in("id", ids)`.
 * Retorna null quando não há filtro de atribuição.
 */
export async function fetchLeadIdsByAttribution(
  empresaId: string,
  filters: LeadOwnershipFilters,
): Promise<{ ids: string[]; truncated: boolean } | null> {
  if (!hasAttributionFilter(filters)) return null;
  const request = applyLeadAttributionFilters(
    attributionFilterTable
      .from("eva_lead_attribution")
      .select("lead_id")
      .eq("empresa_id", empresaId),
    filters,
  ).limit(STATUS_FILTER_ID_LIMIT + 1);
  const { data, error } = await request;
  if (error) throw new Error("Não foi possível filtrar os leads por dono e canal.");
  const ids = ((data ?? []) as Array<{ lead_id?: unknown }>)
    .map((row) => row.lead_id)
    .filter((id): id is string => typeof id === "string");
  return {
    ids: ids.slice(0, STATUS_FILTER_ID_LIMIT),
    truncated: ids.length > STATUS_FILTER_ID_LIMIT,
  };
}

/** Atribuição dos leads já carregados. */
export async function fetchLeadAttributions(leadIds: string[]) {
  const byLead = new Map<string, LeadAttribution>();
  if (!leadIds.length) return byLead;
  const { data, error } = await attributionTable
    .from("eva_lead_attribution")
    .select(`lead_id,${LEAD_ATTRIBUTION_COLUMNS}`)
    .in("lead_id", leadIds.slice(0, STATUS_FILTER_ID_LIMIT));
  if (error) throw new Error("Não foi possível carregar dono e canal dos leads.");
  for (const row of (data ?? []) as Array<Record<string, unknown>>) {
    const attribution = readLeadAttribution(row);
    if (attribution && typeof row.lead_id === "string") byLead.set(row.lead_id, attribution);
  }
  return byLead;
}

/** Filtro aplicado em memória (listas paginadas por RPC própria, como o CRM). */
export function matchesLeadOwnershipFilters(
  filters: LeadOwnershipFilters,
  attribution: LeadAttribution | null,
  status: ClientStatus | null,
) {
  if (filters.status && status !== filters.status) return false;
  if (!hasAttributionFilter(filters)) return true;
  if (!attribution) return false;
  if (filters.channel && attribution.channel !== filters.channel) return false;
  if (filters.ownerKind && attribution.owner_kind !== filters.ownerKind) return false;
  if (filters.ownerId && attribution.owner_id !== filters.ownerId) return false;
  const costCenter = filters.costCenter.trim().toLocaleLowerCase("pt-BR");
  return (
    !costCenter || attribution.cost_center_code.toLocaleLowerCase("pt-BR").includes(costCenter)
  );
}

const TRANSFER_ERRORS: Record<string, string> = {
  lead_owner_transfer_forbidden: "Só a Diretoria ou um admin da empresa troca o dono do lead.",
  lead_owner_transfer_reason_required: "Informe o motivo do repasse.",
  lead_owner_invalid: "Escolha um dono válido.",
  lead_owner_seller_not_member: "Esse vendedor não está ativo nesta empresa.",
  lead_owner_seller_not_in_pipeline: "Esse vendedor não está no pipeline deste lead.",
  lead_owner_unit_invalid: "Essa unidade não está ativa ou não é do tipo escolhido.",
  lead_owner_unit_without_manager: "Essa unidade ainda não tem responsável cadastrado.",
  lead_not_found: "Lead não encontrado.",
};

export function describeLeadOwnerTransferError(error: unknown) {
  const message =
    error &&
    typeof error === "object" &&
    typeof (error as { message?: unknown }).message === "string"
      ? (error as { message: string }).message
      : "";
  const code = Object.keys(TRANSFER_ERRORS).find((key) => message.includes(key));
  return code ? TRANSFER_ERRORS[code] : "Não foi possível trocar o dono do lead.";
}

/** Repasse pela Diretoria (public.eva_lead_owner_transfer): grava quem, quando e o motivo. */
export async function transferLeadOwner(leadId: string, toOwner: string, reason: string) {
  const { data, error } = await evaRpc("eva_lead_owner_transfer", {
    p_lead_id: leadId,
    p_to_owner: toOwner,
    p_reason: reason,
  });
  if (error) throw new Error(describeLeadOwnerTransferError(error));
  return data as { leadId: string; fromOwner: string | null; toOwner: string; changed: boolean };
}
