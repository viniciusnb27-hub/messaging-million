import { describe, expect, it, vi } from "vitest";

vi.mock("@/integrations/supabase/client", () => ({ supabase: {} }));

const { parseReportPresets, restoreReportFilters, serializeReportFilters } =
  await import("@/lib/eva/report-presets");
const empresa = "210fb5a4-9b69-4dd0-a444-77d30c870001";
const otherEmpresa = "210fb5a4-9b69-4dd0-a444-77d30c870002";
const base = { channel: "whatsapp" as const, period: "30d" as const, statuses: [] };

describe("saved report filters", () => {
  it("requires an operation for WhatsApp and omits unselected IDs", () => {
    expect(() => serializeReportFilters(base)).toThrow(/operação/);
    expect(serializeReportFilters({ ...base, agentId: "all" }, empresa)).toEqual({
      period: "30d",
      empresa_id: empresa,
      statuses: [],
    });
  });

  it("only offers presets from the selected operation and channel", () => {
    const preset = {
      id: "e8912e4b-cf70-4f59-9cc7-cb15d38a0001",
      name: "Minha operação",
      channel: "whatsapp",
      filters: { period: "7d", empresa_id: empresa },
    };
    expect(
      parseReportPresets(
        { presets: [preset, { ...preset, filters: { empresa_id: otherEmpresa } }] },
        "whatsapp",
        empresa,
      ),
    ).toHaveLength(1);
    expect(parseReportPresets({ presets: [preset] }, "whatsapp")).toEqual([]);
    expect(parseReportPresets({ presets: [preset] }, "email", empresa)).toEqual([]);
  });

  it("restores JSON dates to Date objects before applying custom filters", () => {
    const [preset] = parseReportPresets(
      {
        presets: [
          {
            id: "e8912e4b-cf70-4f59-9cc7-cb15d38a0001",
            name: "Período",
            channel: "whatsapp",
            filters: {
              empresa_id: empresa,
              period: "custom",
              from: "2026-12-01T03:00:00.000Z",
              to: "2026-12-07T03:00:00.000Z",
            },
          },
        ],
      },
      "whatsapp",
      empresa,
    );
    const filters = restoreReportFilters(preset);
    expect(filters.from).toBeInstanceOf(Date);
    expect(filters.to?.toISOString()).toBe("2026-12-07T03:00:00.000Z");
    expect(() =>
      restoreReportFilters({ ...preset, filters: { ...preset.filters, from: "bad" } }),
    ).toThrow();
  });
});
