import type {
  LeadDataClient,
  LeadVaultFilters,
  LeadVaultOverview,
  LeadVaultSampleRow,
  LeadVaultSegmentResult,
} from "./types";
export type LeadVaultOperation = "overview" | "segment.preview" | "segment.exact" | "sample";
export type LeadVaultTransport = (request: {
  empresaId: string;
  operation: LeadVaultOperation;
  filters?: LeadVaultFilters;
  limit?: number;
}) => Promise<unknown>;
export class HttpLeadDataClient implements LeadDataClient {
  constructor(
    private readonly tenantId: string,
    private readonly empresaId: string,
    private readonly transport: LeadVaultTransport,
  ) {
    if (!tenantId || !empresaId) throw new Error("LEAD_DATA_CONTEXT_REQUIRED");
  }
  private call<T>(
    operation: LeadVaultOperation,
    payload: { filters?: LeadVaultFilters; limit?: number } = {},
  ) {
    return this.transport({ empresaId: this.empresaId, operation, ...payload }).then(
      (value) => value as T,
    );
  }
  getOverview() {
    return this.call<LeadVaultOverview>("overview");
  }
  previewSegment(filters: LeadVaultFilters) {
    return this.call<LeadVaultSegmentResult>("segment.preview", { filters });
  }
  exactCount(filters: LeadVaultFilters) {
    return this.call<LeadVaultSegmentResult>("segment.exact", { filters });
  }
  getSample(filters: LeadVaultFilters, limit = 20) {
    return this.call<LeadVaultSampleRow[]>("sample", {
      filters,
      limit: Math.max(1, Math.min(limit, 100)),
    });
  }
}
