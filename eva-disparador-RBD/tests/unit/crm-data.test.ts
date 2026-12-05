import { beforeEach, describe, expect, it, vi } from "vitest";

const supabaseMock = vi.hoisted(() => {
  const invoke = vi.fn();

  return {
    rest: { invoke },
    rpc(this: { rest: { invoke: typeof invoke } }, name: string, args: Record<string, unknown>) {
      return this.rest.invoke(name, args);
    },
  };
});

vi.mock("@/integrations/supabase/client", () => ({ supabase: supabaseMock }));

import { EMPTY_CRM_FILTERS, searchCrmLeads, toCrmFilteredSearchArgs } from "@/components/crm/data";

describe("CRM data RPC calls", () => {
  beforeEach(() => {
    supabaseMock.rest.invoke.mockReset();
  });

  it("preserves the Supabase client receiver when searching leads", async () => {
    const leads = [{ id: "lead-1", contact_name: "Mobi Medical" }];
    supabaseMock.rest.invoke.mockResolvedValue({ data: leads, error: null });

    await expect(searchCrmLeads("pipeline-1", EMPTY_CRM_FILTERS)).resolves.toEqual(leads);
    expect(supabaseMock.rest.invoke).toHaveBeenCalledWith("crm_search_leads_filtered", {
      p_pipeline_id: "pipeline-1",
      p_search: null,
      p_stage_id: null,
      p_seller_id: null,
      p_lifecycle_status: "active",
      p_business_unit_ids: null,
      p_routed_product_ids: null,
      p_origin_source: null,
      p_attendant_type: null,
      p_portfolio_status: null,
      p_limit: 1000,
      p_after_created_at: null,
      p_after_id: null,
    });
  });

  it("sends global filters and keyset cursor to the server without offset pagination", () => {
    expect(
      toCrmFilteredSearchArgs(
        null,
        {
          ...EMPTY_CRM_FILTERS,
          productIds: ["mobimedical-id", "freemobi-id"],
          originSource: "  Fluxo Digital  ",
          attendantType: "franchise",
          portfolioStatus: "delinquent",
          businessUnitIds: ["unit-a", "unit-b"],
        },
        250,
        { createdAt: "2026-10-14T12:00:00.000Z", id: "lead-cursor" },
      ),
    ).toEqual({
      p_pipeline_id: null,
      p_search: null,
      p_stage_id: null,
      p_seller_id: null,
      p_lifecycle_status: "active",
      p_business_unit_ids: ["unit-a", "unit-b"],
      p_routed_product_ids: ["mobimedical-id", "freemobi-id"],
      p_origin_source: "Fluxo Digital",
      p_attendant_type: "franchise",
      p_portfolio_status: "delinquent",
      p_limit: 250,
      p_after_created_at: "2026-10-14T12:00:00.000Z",
      p_after_id: "lead-cursor",
    });
  });
});
