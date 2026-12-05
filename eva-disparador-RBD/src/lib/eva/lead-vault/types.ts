export type LeadVaultDataMode = "DEMO" | "LEGACY" | "SHADOW" | "NODE_PRIMARY";
export type LeadFreshness = "FRESH" | "STALE" | "UNKNOWN" | "SOURCE_UNAVAILABLE";
export type LeadEvidenceClass = "FACT" | "DERIVED_RULE" | "INFERENCE" | "UNKNOWN";
export type LeadPhoneClass =
  | "VALID_MOBILE"
  | "PROBABLE_MOBILE_REVIEW"
  | "LANDLINE"
  | "INVALID"
  | "AMBIGUOUS"
  | "UNKNOWN";
export type LeadVaultFilters = {
  source: "ALL" | "RECEITA" | "IFOOD" | "RECEITA_IFOOD";
  activeOnly: boolean;
  mei: "ALL" | "YES" | "NO";
  ifood: "ALL" | "YES" | "NO";
  market: string;
  cnae: string;
  phone: "ALL" | LeadPhoneClass;
  uf: string;
  city: string;
  contactState: "ALL" | "NEVER_CONTACTED" | "CONTACTED";
  fit: "ALL" | "HIGH" | "MEDIUM" | "LOW" | "UNASSESSED";
};
export type LeadVaultMetric = {
  key: "total" | "active" | "mei" | "ifood" | "whatsappValid" | "eligible";
  label: string;
  value: number;
  helper: string;
  evidenceClass: LeadEvidenceClass;
};
export type LeadVaultSegmentResult = {
  universe: number;
  contactable: number;
  eligible: number;
  suppressed: number;
  duplicates: number;
  stale: number;
  estimated: boolean;
  observedAt: string;
  freshness: LeadFreshness;
};
export type LeadVaultBreakdownRow = {
  key: string;
  label: string;
  total: number;
  mei: number;
  ifood: number;
  whatsappValid: number;
  eligible: number;
};
export type LeadVaultSampleRow = {
  id: string;
  displayName: string;
  cnpj: string;
  uf: string;
  city: string;
  market: string;
  cnae: string;
  mei: boolean;
  ifood: boolean;
  phoneClass: LeadPhoneClass;
  fit: "HIGH" | "MEDIUM" | "LOW" | "UNASSESSED";
  evidenceClass: LeadEvidenceClass;
};
export type LeadVaultOverview = {
  dataMode: LeadVaultDataMode;
  sourceLabel: string;
  freshness: LeadFreshness;
  observedAt: string;
  metrics: LeadVaultMetric[];
  geography: LeadVaultBreakdownRow[];
  markets: LeadVaultBreakdownRow[];
  ifood: LeadVaultBreakdownRow[];
  quality: Array<{ label: string; valuePct: number; helper: string }>;
};
export type LeadVaultPreset = {
  id: string;
  title: string;
  description: string;
  filters: Partial<LeadVaultFilters>;
};
export interface LeadDataClient {
  getOverview(): Promise<LeadVaultOverview>;
  previewSegment(filters: LeadVaultFilters): Promise<LeadVaultSegmentResult>;
  exactCount(filters: LeadVaultFilters): Promise<LeadVaultSegmentResult>;
  getSample(filters: LeadVaultFilters, limit?: number): Promise<LeadVaultSampleRow[]>;
}
export const DEFAULT_LEAD_VAULT_FILTERS: LeadVaultFilters = {
  source: "ALL",
  activeOnly: true,
  mei: "ALL",
  ifood: "ALL",
  market: "ALL",
  cnae: "",
  phone: "ALL",
  uf: "ALL",
  city: "",
  contactState: "ALL",
  fit: "ALL",
};
export type LeadVaultReadContext = { tenantId: string; empresaId: string; ownerCLevel: true };
export const LEAD_VAULT_EXTERNAL_EFFECTS = false as const;
