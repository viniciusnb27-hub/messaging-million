export type PublicDataCapability =
  | "company.cnpj.lookup"
  | "postal.cep.lookup_v2"
  | "calendar.holidays"
  | "banking.banks"
  | "banking.pix_participants"
  | "geo.ddd"
  | "economic.rates"
  | "economic.fx";

export type SourceClass =
  | "YATTA_INTERNAL_AUTHORITATIVE"
  | "OFFICIAL_DIRECT"
  | "OFFICIAL_AGGREGATOR"
  | "TRUSTED_EXTERNAL_REFERENCE"
  | "USER_SUPPLIED"
  | "DERIVED"
  | "UNVERIFIED";

export type FreshnessClass = "LIVE" | "FRESH_CACHE" | "STALE_ALLOWED" | "UNKNOWN";
export type ConflictState =
  | "MATCH"
  | "PARTIAL_MATCH"
  | "FIELD_CONFLICT"
  | "MAJOR_CONFLICT"
  | "SOURCE_UNAVAILABLE"
  | "STALE_CONFLICT";

export interface Provenance {
  request_id: string;
  trace_id: string;
  capability: PublicDataCapability;
  provider: string;
  provider_endpoint: string | null;
  original_source: string | null;
  retrieved_at: string;
  provider_observed_at: string | null;
  cache_status: "MISS" | "HIT" | "STALE" | "BYPASS";
  cache_age_seconds: number | null;
  freshness_class: FreshnessClass;
  confidence_class: "AUTHORITATIVE_SOURCE_PROXY" | "TRUSTED_AGGREGATOR" | "DERIVED" | "UNVERIFIED";
  normalization_version: string;
  source_reference: string;
  warnings: string[];
}

export interface Evidence {
  evidence_id: string;
  capability: PublicDataCapability;
  subject_hash: string;
  source_class: SourceClass;
  source_id: string;
  authority: string;
  retrieved_at: string;
  source_updated_at: string | null;
  fresh_until: string;
  normalization_version: string;
  confidence: Provenance["confidence_class"];
  warnings: string[];
  conflicts: ConflictState[];
  trace_id: string;
}

export interface CompanyContext {
  cnpj: string;
  legal_name: string | null;
  trade_name: string | null;
  registration_status: string | null;
  opened_at: string | null;
  legal_nature: string | null;
  size: string | null;
  primary_activity: string | null;
  secondary_activities: string[];
  address: Record<string, string | null> | null;
  tax: Record<string, unknown> | null;
}

export interface PublicDataResult<T> {
  value: T | null;
  provenance: Provenance;
  evidence: Evidence;
  conflicts: Array<{ field: string; primary: unknown; secondary: unknown; action: string }>;
  warnings: string[];
}

export const CNPJ_AUTHORITY = "YATTA_COFRE_CNPJ" as const;
export const BRASILAPI_PROVIDER = "BRASILAPI" as const;
