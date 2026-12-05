export const LEAD_DATA_QUERY_TIMEOUT_MS = 5_000;
export const LEAD_DATA_SAMPLE_LIMIT_MAX = 100;
export const LEAD_DATA_CONTACTS_PAGE_MAX = 200;

export const LEAD_DATA_QUERY_NAMES = Object.freeze({
  overview: "lead_vault_overview_v1",
  preview: "lead_vault_segment_preview_v1",
  exact: "lead_vault_segment_exact_v1",
  sample: "lead_vault_sample_v1",
  contacts: "lead_vault_contacts_v1",
});

export class LeadDataPostgresAdapterNotConfigured extends Error {
  constructor(message = "LEAD_DATA_POSTGRES_ADAPTER_NOT_CONFIGURED") {
    super(message);
    this.name = "LeadDataPostgresAdapterNotConfigured";
  }
}

/**
 * Contract only. Implement after source-clone schema discovery. Implementations
 * must use fixed prepared SQL owned by code, never user-supplied SQL.
 */
export class LeadDataPostgresAdapter {
  constructor(_options = {}) {
    throw new LeadDataPostgresAdapterNotConfigured();
  }

  async overview(_context) {
    throw new LeadDataPostgresAdapterNotConfigured();
  }
  async previewSegment(_context) {
    throw new LeadDataPostgresAdapterNotConfigured();
  }
  async exactSegment(_context) {
    throw new LeadDataPostgresAdapterNotConfigured();
  }
  async sample(_context) {
    throw new LeadDataPostgresAdapterNotConfigured();
  }
  /**
   * Campaign audience page (S4). Keyset pagination by CNPJ over MEI + active + valid
   * mobile rows: returns { rows: [{ cnpj, name, phone, city, uf, cnae }], nextCursor }.
   * Phones leave the node only through this operation, only to the EVA server.
   */
  async contacts(_context) {
    throw new LeadDataPostgresAdapterNotConfigured();
  }
}

export const leadDataPostgresAdapterRequirements = Object.freeze({
  databaseRole: "lead_data_api_ro",
  statementTimeoutMs: LEAD_DATA_QUERY_TIMEOUT_MS,
  readOnlyTransaction: true,
  genericSql: false,
  userProvidedSql: false,
  maxSampleRows: LEAD_DATA_SAMPLE_LIMIT_MAX,
  maxContactsPage: LEAD_DATA_CONTACTS_PAGE_MAX,
  requiredEvidence: [
    "SOURCE_CLONE_VALIDATED",
    "SOURCE_FRESHNESS_VALIDATED",
    "SOURCE_CLONE_READ_ONLY",
    "SOURCE_CLONE_PRIVATE_ONLY",
    "LEAD_DATA_SCHEMA_INVENTORY",
    "LEAD_DATA_QUERY_PLAN_REVIEW",
  ],
});
