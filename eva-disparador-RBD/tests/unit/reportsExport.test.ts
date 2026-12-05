import * as XLSX from "xlsx";
import { describe, expect, it } from "vitest";
import {
  buildReportCsvContent,
  buildReportWorkbook,
  type ReportExportData,
  type ReportExportMeta,
} from "@/lib/reportsExport";

describe("reportsExport", () => {
  const meta: ReportExportMeta = {
    channelLabel: "WhatsApp",
    periodLabel: "01/07/2026 - 10/07/2026",
    agentLabel: "Maria",
    deviceLabel: "Chip 01",
    campaignLabel: "Campanha Julho",
    statusesLabel: "sent, failed",
    dddLabel: "11",
    stateLabel: "SP",
    macroRegionLabel: "Sudeste",
  };

  const data: ReportExportData = {
    summary: {
      prospected: 12,
      replies: 6,
      reply_rate: 50,
      clinic_accounts: 3,
      conversion_rate: 25,
    },
    daily: [
      {
        date: "2026-07-01",
        prospected: 5,
        replies: 2,
        reply_rate: 40,
        clinic_accounts: 1,
        conversion_rate: 20,
      },
    ],
    byAgent: [
      {
        agent_id: "agent-1",
        agent_name: "Maria",
        device_id: "device-1",
        device_name: "Chip 01",
        prospected: 12,
        replies: 6,
        reply_rate: 50,
        clinic_accounts: 3,
        conversion_rate: 25,
      },
    ],
    byCampaign: [
      {
        campaign_id: "campaign-1",
        campaign_name: "Campanha Julho",
        prospected: 12,
        replies: 6,
        reply_rate: 50,
        clinic_accounts: 3,
        conversion_rate: 25,
      },
    ],
    byGeography: [
      {
        geography_label: "Sudeste / SP / 11",
        ddd: "11",
        state: "SP",
        macro_region: "Sudeste",
        prospected: 12,
        replies: 6,
        reply_rate: 50,
        clinic_accounts: 3,
        conversion_rate: 25,
      },
    ],
    filteredRecords: [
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
    recordsTruncated: false,
    historicalEstimatedCount: 321,
  };

  it("builds a BOM-prefixed CSV with all report sections", () => {
    const csv = buildReportCsvContent(data, meta);

    expect(csv.startsWith("\uFEFF")).toBe(true);
    expect(csv).toContain("Resumo");
    expect(csv).toContain("Campanhas");
    expect(csv).toContain("Geografia");
    expect(csv).toContain("Agentes");
    expect(csv).toContain("Dados filtrados");
    expect(csv).toContain("2026-07-01T12:00:00Z");
    expect(csv).toContain("Campanha Julho");
    expect(csv).toContain("Sudeste / SP / 11");
  });

  it("builds an XLSX workbook with the expected tabs", async () => {
    const workbook = await buildReportWorkbook(data, meta);

    expect(workbook.SheetNames).toEqual([
      "Resumo",
      "Campanhas",
      "Geografia",
      "Agentes",
      "Serie diária",
      "Dados filtrados",
    ]);

    const summarySheet = XLSX.utils.sheet_to_json<(string | number)[]>(workbook.Sheets.Resumo, {
      header: 1,
    });
    const campaignsSheet = XLSX.utils.sheet_to_json<Record<string, string | number>>(
      workbook.Sheets.Campanhas,
    );
    const filteredSheet = XLSX.utils.sheet_to_json<Record<string, string | number>>(
      workbook.Sheets["Dados filtrados"],
    );

    expect(summarySheet[0]).toEqual(["Resumo"]);
    expect(summarySheet.flat()).toContain("Campanha");
    expect(campaignsSheet[0]?.campanha).toBe("Campanha Julho");
    expect(filteredSheet[0]?.evento).toBe("2026-07-01T12:00:00Z");
  });
});
