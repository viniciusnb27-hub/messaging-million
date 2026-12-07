import { z } from "zod";
import type { ReportFilters } from "@/hooks/useReports";
import { supabase } from "@/integrations/supabase/client";

const storedFiltersSchema = z.object({
  period: z.enum(["today", "7d", "30d", "custom"]).default("30d"),
  from: z.string().datetime({ offset: true }).optional(),
  to: z.string().datetime({ offset: true }).optional(),
  empresa_id: z.string().uuid().optional(),
  agent_id: z.string().uuid().optional(),
  device_id: z.string().uuid().optional(),
  campaign_id: z.string().uuid().optional(),
  statuses: z.array(z.string()).default([]),
  ddd: z.string().optional(),
  state: z.string().optional(),
  macro_region: z.string().optional(),
  category: z.enum(["marketing", "transactional"]).optional(),
});

const presetSchema = z.object({
  id: z.string().uuid(),
  name: z.string(),
  channel: z.enum(["whatsapp", "email"]),
  filters: storedFiltersSchema,
});
const presetsSchema = z.object({ presets: z.array(presetSchema) });
export type ReportPreset = z.infer<typeof presetSchema>;

export function serializeReportFilters(filters: ReportFilters, empresaId?: string) {
  if (filters.channel === "whatsapp" && !empresaId) {
    throw new Error("Selecione uma operação para salvar este relatório.");
  }
  const selected = (value?: string) => (value && value !== "all" ? value : undefined);
  return storedFiltersSchema.parse({
    period: filters.period,
    from: filters.period === "custom" ? filters.from?.toISOString() : undefined,
    to: filters.period === "custom" ? filters.to?.toISOString() : undefined,
    empresa_id: filters.channel === "whatsapp" ? empresaId : undefined,
    agent_id: filters.channel === "whatsapp" ? selected(filters.agentId) : undefined,
    device_id: filters.channel === "whatsapp" ? selected(filters.deviceId) : undefined,
    campaign_id: selected(filters.campaignId),
    statuses: filters.statuses,
    ddd: filters.ddd,
    state: filters.state,
    macro_region: filters.macroRegion,
    category: filters.channel === "email" ? filters.campaignCategory : undefined,
  });
}

export function restoreReportFilters(preset: ReportPreset): ReportFilters {
  const stored = storedFiltersSchema.parse(preset.filters);
  return {
    channel: preset.channel,
    period: stored.period,
    from: stored.from ? new Date(stored.from) : undefined,
    to: stored.to ? new Date(stored.to) : undefined,
    agentId: stored.agent_id ?? "all",
    deviceId: stored.device_id ?? "all",
    campaignId: stored.campaign_id ?? "all",
    statuses: stored.statuses,
    ddd: stored.ddd,
    state: stored.state,
    macroRegion: stored.macro_region,
    campaignCategory: stored.category,
  };
}

export function parseReportPresets(
  payload: unknown,
  channel: ReportFilters["channel"],
  empresaId?: string,
): ReportPreset[] {
  return presetsSchema
    .parse(payload)
    .presets.filter(
      (preset) =>
        preset.channel === channel &&
        (channel === "email" || (Boolean(empresaId) && preset.filters.empresa_id === empresaId)),
    );
}

export async function listReportPresets(channel: ReportFilters["channel"], empresaId?: string) {
  const { data, error } = await supabase.functions.invoke("report-presets", {
    body: { action: "list" },
  });
  if (error) throw new Error("Não foi possível carregar os relatórios salvos.");
  return parseReportPresets(data, channel, empresaId);
}

export async function saveReportPreset(name: string, filters: ReportFilters, empresaId?: string) {
  const { error } = await supabase.functions.invoke("report-presets", {
    body: {
      action: "save",
      name: name.trim(),
      channel: filters.channel,
      filters: serializeReportFilters(filters, empresaId),
    },
  });
  if (error) throw new Error("Não foi possível salvar o relatório. Tente novamente.");
}
