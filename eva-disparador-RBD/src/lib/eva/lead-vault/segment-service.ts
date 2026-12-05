import type { LeadDataClient, LeadVaultFilters, LeadVaultSegmentResult } from "./types";

const FILTER_KEYS = new Set([
  "source",
  "activeOnly",
  "mei",
  "ifood",
  "market",
  "cnae",
  "phone",
  "uf",
  "city",
  "contactState",
  "fit",
]);
const FILTER_VALUES = new Set([
  "ALL",
  "RECEITA",
  "IFOOD",
  "RECEITA_IFOOD",
  "YES",
  "NO",
  "NEVER_CONTACTED",
  "CONTACTED",
  "VALID_MOBILE",
  "PROBABLE_MOBILE_REVIEW",
  "LANDLINE",
  "INVALID",
  "AMBIGUOUS",
  "UNKNOWN",
  "HIGH",
  "MEDIUM",
  "LOW",
  "UNASSESSED",
]);
/** Shared fail-closed validator for persisted segment filters. */
export function validateLeadVaultFilters(filters: LeadVaultFilters): void {
  for (const [key, value] of Object.entries(filters)) {
    if (!FILTER_KEYS.has(key) || (typeof value !== "boolean" && typeof value !== "string"))
      throw new Error("LEAD_VAULT_FILTER_NOT_ALLOWED");
    if (
      typeof value === "string" &&
      (value.length > 120 ||
        (value !== "" &&
          !FILTER_VALUES.has(value) &&
          !["market", "cnae", "uf", "city"].includes(key)))
    )
      throw new Error("LEAD_VAULT_FILTER_NOT_ALLOWED");
  }
}

export type LeadVaultSegmentRecord = {
  id: string;
  empresa_id: string;
  name: string;
  description: string | null;
  channel: "whatsapp" | "email" | "both";
  filters: unknown;
  active: boolean;
  created_by: string | null;
};
export type SegmentDb = {
  from(table: "crm_campaign_segments"): {
    select(columns: string): {
      eq(
        column: string,
        value: string,
      ): {
        order(
          column: string,
          options: { ascending: boolean },
        ): Promise<{ data: LeadVaultSegmentRecord[] | null; error: { message: string } | null }>;
      };
    };
    insert(row: Record<string, unknown>): {
      select(columns: string): {
        single(): Promise<{
          data: LeadVaultSegmentRecord | null;
          error: { message: string } | null;
        }>;
      };
    };
  };
};
export type SegmentServiceContext = { empresaId: string; userId: string; ownerCLevel: true };
export async function listLeadVaultSegments(db: SegmentDb, context: SegmentServiceContext) {
  if (!context.empresaId || !context.userId || context.ownerCLevel !== true)
    throw new Error("LEAD_VAULT_CONTEXT_REQUIRED");
  const result = await db
    .from("crm_campaign_segments")
    .select("*")
    .eq("empresa_id", context.empresaId)
    .order("updated_at", { ascending: false });
  if (result.error) throw new Error(result.error.message);
  return result.data ?? [];
}
export async function createLeadVaultSegment(
  db: SegmentDb,
  context: SegmentServiceContext,
  input: {
    name: string;
    description?: string;
    channel?: "whatsapp" | "email" | "both";
    filters: LeadVaultFilters;
    schemaVersion?: 1;
    externalEffects?: false;
  },
) {
  if (!context.empresaId || !context.userId || context.ownerCLevel !== true)
    throw new Error("LEAD_VAULT_CONTEXT_REQUIRED");
  if (input.schemaVersion !== 1 || input.externalEffects !== false)
    throw new Error("LEAD_VAULT_CONTRACT_REQUIRED");
  if (input.name.trim().length < 2 || input.name.trim().length > 160)
    throw new Error("LEAD_VAULT_SEGMENT_NAME_INVALID");
  if (input.description !== undefined && input.description.length > 500)
    throw new Error("LEAD_VAULT_SEGMENT_DESCRIPTION_INVALID");
  if (input.channel !== undefined && !["whatsapp", "email", "both"].includes(input.channel))
    throw new Error("LEAD_VAULT_SEGMENT_CHANNEL_INVALID");
  validateLeadVaultFilters(input.filters);
  const result = await db
    .from("crm_campaign_segments")
    .insert({
      empresa_id: context.empresaId,
      name: input.name.trim(),
      description: input.description ?? null,
      channel: input.channel ?? "whatsapp",
      filters: { schemaVersion: 1, externalEffects: false, ...input.filters },
      created_by: context.userId,
      active: true,
    })
    .select("*")
    .single();
  if (result.error || !result.data)
    throw new Error(result.error?.message ?? "LEAD_VAULT_SEGMENT_CREATE_FAILED");
  return result.data;
}
export async function exactLeadVaultCount(
  client: LeadDataClient,
  filters: LeadVaultFilters,
): Promise<LeadVaultSegmentResult> {
  const result = await client.exactCount(filters);
  if (result.estimated || result.freshness !== "FRESH")
    throw new Error("LEAD_VAULT_EXACT_COUNT_REQUIRED");
  return result;
}
