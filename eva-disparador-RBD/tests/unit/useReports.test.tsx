import { beforeEach, describe, expect, it, vi } from "vitest";
import {
  fetchOperationalReport,
  normalizeOperationalReportPayload,
  serializeReportFilters,
  type ReportFilters,
} from "@/hooks/useReports";

const rpcMock = vi.fn();

vi.mock("@/integrations/supabase/client", () => ({
  supabase: {
    rpc: (...args: unknown[]) => rpcMock(...args),
  },
}));

describe("useReports", () => {
  const baseFilters: ReportFilters = {
    channel: "whatsapp",
    period: "custom",
    from: new Date(2026, 6, 1),
    to: new Date(2026, 6, 10),
    agentId: "agent-1",
    deviceId: "device-9",
    campaignId: "campaign-2",
    statuses: ["sent", "failed"],
    ddd: "11",
    state: "SP",
    macroRegion: "Sudeste",
  };

  beforeEach(() => {
    rpcMock.mockReset();
  });

  it("serializes the full report filter payload for the RPC", () => {
    const expectedFrom = new Date(2026, 6, 1);
    expectedFrom.setHours(0, 0, 0, 0);
    const expectedTo = new Date(2026, 6, 10);
    expectedTo.setHours(23, 59, 59, 999);

    expect(serializeReportFilters(baseFilters)).toEqual({
      channel: "whatsapp",
      period: "custom",
      from: expectedFrom.toISOString(),
      to: expectedTo.toISOString(),
      agent_id: "agent-1",
      device_id: "device-9",
      campaign_id: "campaign-2",
      statuses: ["sent", "failed"],
      ddd: "11",
      state: "SP",
      macro_region: "Sudeste",
    });
  });

  it("calls the RPC helper with the serialized filters and normalizes the payload", async () => {
    rpcMock.mockResolvedValue({
      data: {
        summary: {
          prospected_count: 12,
          replies: 6,
          response_rate: 50,
          accounts_created: 3,
          conversionRate: 25,
          historical_estimated_count: 2,
        },
        daily: [
          {
            day: "2026-07-01",
            sent_count: 10,
            responded_count: 4,
            clinic_account_count: 2,
            conversion_rate: 20,
          },
        ],
        by_agent: [
          {
            id: "agent-1",
            name: "Maria",
            device_name: "Chip 01",
            prospected: 12,
            replies: 6,
            reply_rate: 50,
            clinic_accounts: 3,
            conversion_rate: 25,
          },
        ],
        by_campaign: [
          {
            id: "campaign-2",
            title: "Campanha Julho",
            prospected: 12,
            replies: 6,
            reply_rate: 50,
            clinic_accounts: 3,
            conversion_rate: 25,
          },
        ],
        by_geography: [
          {
            state: "SP",
            macro_region: "Sudeste",
            prospected: 8,
            replies: 4,
            reply_rate: 50,
            clinic_accounts: 2,
            conversion_rate: 25,
          },
        ],
        filter_options: {
          agents: [{ id: "agent-1", name: "Maria" }],
          devices: [{ id: "device-9", name: "Chip 01" }],
          campaigns: [{ id: "campaign-2", name: "Campanha Julho" }],
          statuses: ["sent", "failed"],
          ddds: ["11"],
          states: ["SP"],
          macro_regions: ["Sudeste"],
        },
        historical_estimated_count: 321,
        filtered_records: [
          {
            event_at: "2026-07-01T12:00:00Z",
            campaign_name: "Campanha Julho",
            agent_name: "Maria",
            device_name: "Chip 01",
            status: "sent",
            ddd: "11",
            state: "SP",
            macro_region: "Sudeste",
          },
        ],
      },
      error: null,
    });

    const result = await fetchOperationalReport(
      baseFilters,
      "00000000-0000-0000-0000-000000000001",
      rpcMock,
    );

    expect(rpcMock).toHaveBeenCalledWith("get_operational_report", {
      p_empresa_id: "00000000-0000-0000-0000-000000000001",
      p_filters: expect.objectContaining({
        agent_id: "agent-1",
        device_id: "device-9",
        campaign_id: "campaign-2",
        statuses: ["sent", "failed"],
      }),
    });

    expect(result.summary).toEqual({
      prospected: 12,
      replies: 6,
      reply_rate: 50,
      clinic_accounts: 3,
      conversion_rate: 25,
    });
    expect(result.byAgent[0]?.agent_name).toBe("Maria");
    expect(result.byCampaign[0]?.campaign_name).toBe("Campanha Julho");
    expect(result.byGeography[0]?.geography_label).toBe("Sudeste / SP");
    expect(result.historicalEstimatedCount).toBe(2);
    expect(result.filteredRecords[0]?.campaign_name).toBe("Campanha Julho");
  });

  it("surfaces RPC failures without swallowing the error", async () => {
    rpcMock.mockResolvedValue({
      data: null,
      error: new Error("rpc exploded"),
    });

    await expect(
      fetchOperationalReport(baseFilters, "00000000-0000-0000-0000-000000000001", rpcMock),
    ).rejects.toThrow("rpc exploded");
  });

  it("routes e-mail reports to the e-mail RPC and preserves the channel filter", async () => {
    rpcMock.mockResolvedValue({ data: { summary: { delivered: 3, prospected: 4 } }, error: null });

    const result = await fetchOperationalReport(
      { ...baseFilters, channel: "email" },
      null,
      rpcMock,
    );

    expect(rpcMock).toHaveBeenCalledWith("get_email_operational_report", {
      p_filters: expect.objectContaining({ channel: "email" }),
    });
    expect(result.summary).toMatchObject({ prospected: 4, delivered: 3 });
  });

  it("fails closed when a WhatsApp report has no selected company", async () => {
    await expect(fetchOperationalReport(baseFilters, null, rpcMock)).rejects.toThrow(
      "empresa_context_required",
    );
    expect(rpcMock).not.toHaveBeenCalled();
  });

  it("normalizes aliased payload keys outside the hook as a pure helper", () => {
    expect(
      normalizeOperationalReportPayload({
        summary: {
          sent: "9",
          reply_count: "3",
          responseRate: "33",
          created_accounts: "2",
          account_conversion_rate: "66",
        },
      }),
    ).toEqual({
      summary: {
        prospected: 9,
        replies: 3,
        reply_rate: 33,
        clinic_accounts: 2,
        conversion_rate: 66,
      },
      daily: [],
      byAgent: [],
      byCampaign: [],
      byGeography: [],
      filterOptions: {
        agents: [],
        devices: [],
        campaigns: [],
        statuses: [
          "pending",
          "processing",
          "sent",
          "replied",
          "error",
          "delivery_unknown",
          "cancelled",
        ],
        ddds: [],
        states: [],
        macroRegions: [],
      },
      filteredRecords: [],
      recordsTruncated: false,
      historicalEstimatedCount: 0,
    });
  });
});
