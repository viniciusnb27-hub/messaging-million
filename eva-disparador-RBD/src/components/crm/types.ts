export type Pipeline = {
  id: string;
  name: string;
  owner_id: string;
  position: number;
  created_at: string;
  empresa_id?: string;
  product_key?: string | null;
};
export type Stage = {
  id: string;
  pipeline_id: string;
  name: string;
  position: number;
  color: string;
  empresa_id?: string;
  /** Funil MobiMedical ligado ao status do cliente (20261026910000); nulo nos outros pipelines. */
  funnel_key?: string | null;
  funnel_block?: string | null;
  funnel_mode?: string | null;
  /** Fase do funil inteligente (Trem 47); nulo enquanto a F4 não publica. */
  funnel_phase?: string | null;
  /** Preenchido quando a F4 arquiva a etapa (ex.: COM_VENDEDOR); etapa arquivada não é coluna. */
  archived_at?: string | null;
};
export type Lead = {
  id: string;
  empresa_id: string;
  pipeline_id: string;
  stage_id: string;
  conversation_id: string | null;
  contact_name: string;
  contact_number: string | null;
  primary_email: string | null;
  lifecycle_status: "active" | "qualified" | "converted" | "lost" | "archived";
  assigned_seller_id: string | null;
  lead_queue_id: string | null;
  claimed_from_queue_id: string | null;
  claimed_at: string | null;
  value: number | null;
  notes: string;
  position: number;
  created_at: string;
  updated_at: string;
  erp_sync_status: string;
  erp_last_error: string | null;
};
export type Seller = { id: string; name: string | null; email: string | null; active: boolean };
export type PipelineSeller = { pipeline_id: string; seller_id: string; position: number };
export type ChatMessage = { id: string; role: string; content: string | null; created_at: string };

export type CrmViewMode = "kanban" | "list";

export type CrmLeadFilters = {
  search: string;
  stageId: string | null;
  sellerId: string | null;
  lifecycleStatus: Lead["lifecycle_status"] | null;
  productIds: string[];
  originSource: string;
  attendantType: "ai" | "assigned" | "franchise" | null;
  portfolioStatus: "paid" | "delinquent" | null;
  businessUnitIds: string[];
};

export type CrmLeadBusinessUnit = { id: string; empresa_id: string; name: string };

export type LeadIdentity = {
  id: string;
  kind: "phone" | "email" | "external" | "phone_br";
  canonical_value: string;
  display_value: string | null;
  verified_at: string | null;
  first_seen_at: string;
  last_seen_at: string;
};

export type LeadAuditEvent = {
  id: string;
  source: string;
  action: string;
  metadata: Record<string, unknown>;
  actor_user_id: string | null;
  created_at: string;
};

export type LeadDuplicateCandidate = {
  lead_id: string;
  contact_name: string;
  contact_number: string | null;
  primary_email: string | null;
  matched_on: Array<"phone" | "email" | "phone_br" | "cpf" | "cnpj">;
};

export const stageColorClasses: Record<string, string> = {
  slate: "bg-muted-foreground",
  blue: "bg-info",
  mint: "bg-primary",
  amber: "bg-warning",
  red: "bg-destructive",
};
