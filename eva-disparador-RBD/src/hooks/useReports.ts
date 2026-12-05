import { useEffect, useMemo, useState } from "react";
import type { Json } from "@/integrations/supabase/types";
import { evaRpc, type EvaRpcError } from "@/integrations/supabase/rpc";
import { useEvaV11Runtime } from "@/hooks/useEvaV11Runtime";

export type Period = "today" | "7d" | "30d" | "custom";
export type ReportChannel = "whatsapp" | "email";

export interface ReportFilters {
  channel: ReportChannel;
  period: Period;
  from?: Date;
  to?: Date;
  agentId?: string;
  deviceId?: string;
  campaignId?: string;
  statuses: string[];
  ddd?: string;
  state?: string;
  macroRegion?: string;
  campaignCategory?: "marketing" | "transactional";
}

export interface ReportSummary {
  prospected: number;
  replies: number;
  reply_rate: number;
  clinic_accounts: number;
  conversion_rate: number;
  delivered?: number;
  bounced?: number;
  complained?: number;
  suppressed?: number;
  delivery_unknown?: number;
}

export interface DailyPoint extends ReportSummary {
  date: string;
}

export interface ReportOption {
  id: string;
  name: string;
}

export interface AgentReportRow extends ReportSummary {
  agent_id: string;
  agent_name: string;
  device_id: string | null;
  device_name: string | null;
}

export interface CampaignReportRow extends ReportSummary {
  campaign_id: string;
  campaign_name: string;
}

export interface GeographyReportRow extends ReportSummary {
  geography_label: string;
  ddd: string | null;
  state: string | null;
  macro_region: string | null;
}

export interface FilteredReportRecord {
  campaign_name: string;
  agent_name: string;
  device_name: string | null;
  status: string;
  event_at: string | null;
  ddd: string;
  state: string;
  macro_region: string;
}

export interface ReportFilterOptions {
  agents: ReportOption[];
  devices: ReportOption[];
  campaigns: ReportOption[];
  statuses: string[];
  ddds: string[];
  states: string[];
  macroRegions: string[];
}

export interface OperationalReportData {
  summary: ReportSummary | null;
  daily: DailyPoint[];
  byAgent: AgentReportRow[];
  byCampaign: CampaignReportRow[];
  byGeography: GeographyReportRow[];
  filteredRecords: FilteredReportRecord[];
  recordsTruncated: boolean;
  filterOptions: ReportFilterOptions;
  historicalEstimatedCount: number;
}

interface UseReportsResult extends OperationalReportData {
  rows: AgentReportRow[];
  totals: ReportSummary | null;
  agents: ReportOption[];
  devices: ReportOption[];
  campaigns: ReportOption[];
  statuses: string[];
  ddds: string[];
  states: string[];
  macroRegions: string[];
  loading: boolean;
  error: Error | null;
}

type RawRecord = Record<string, unknown>;
type RpcResponse = { data: unknown; error: Error | EvaRpcError | null };
type RpcInvoker = (
  fn: "get_email_operational_report" | "get_operational_report",
  args: { p_empresa_id?: string; p_filters: Record<string, Json> },
) => Promise<RpcResponse>;

const REPORT_STATUSES = [
  "pending",
  "processing",
  "sent",
  "replied",
  "error",
  "delivery_unknown",
  "cancelled",
];

const SUMMARY_KEYS = {
  prospected: ["prospected", "prospected_count", "sent", "sent_count", "total_sent"],
  replies: ["replies", "reply_count", "responded", "responded_count"],
  reply_rate: ["reply_rate", "replyRate", "response_rate", "responseRate"],
  clinic_accounts: [
    "clinic_accounts",
    "clinic_account_count",
    "accounts_created",
    "created_accounts",
  ],
  conversion_rate: [
    "conversion_rate",
    "conversionRate",
    "clinic_conversion_rate",
    "account_conversion_rate",
  ],
} as const;

const EMPTY_FILTER_OPTIONS: ReportFilterOptions = {
  agents: [],
  devices: [],
  campaigns: [],
  statuses: REPORT_STATUSES,
  ddds: [],
  states: [],
  macroRegions: [],
};

export function getPeriodRange(filters: ReportFilters): { from: Date; to: Date } {
  const to = filters.to ? new Date(filters.to) : new Date();
  const from = filters.from ? new Date(filters.from) : new Date(to);

  to.setHours(23, 59, 59, 999);
  from.setHours(0, 0, 0, 0);

  if (filters.period === "today") {
    const start = new Date();
    start.setHours(0, 0, 0, 0);
    return { from: start, to: new Date() };
  }

  if (filters.period === "7d") {
    const start = new Date();
    start.setHours(0, 0, 0, 0);
    start.setDate(start.getDate() - 6);
    return { from: start, to: new Date() };
  }

  if (filters.period === "30d") {
    const start = new Date();
    start.setHours(0, 0, 0, 0);
    start.setDate(start.getDate() - 29);
    return { from: start, to: new Date() };
  }

  return { from, to };
}

export function createEmptyReportData(): OperationalReportData {
  return {
    summary: null,
    daily: [],
    byAgent: [],
    byCampaign: [],
    byGeography: [],
    filteredRecords: [],
    recordsTruncated: false,
    filterOptions: EMPTY_FILTER_OPTIONS,
    historicalEstimatedCount: 0,
  };
}

function asRecord(value: unknown): RawRecord {
  return value !== null && typeof value === "object" && !Array.isArray(value)
    ? (value as RawRecord)
    : {};
}

function asArray<T = unknown>(value: unknown): T[] {
  return Array.isArray(value) ? (value as T[]) : [];
}

function pickString(record: RawRecord, keys: string[], fallback = ""): string {
  for (const key of keys) {
    const value = record[key];
    if (typeof value === "string" && value.trim()) return value.trim();
  }
  return fallback;
}

function pickNullableString(record: RawRecord, keys: string[]): string | null {
  const value = pickString(record, keys);
  return value || null;
}

function pickNumber(record: RawRecord, keys: readonly string[]): number {
  for (const key of keys) {
    const value = record[key];
    if (typeof value === "number" && Number.isFinite(value)) return value;
    if (typeof value === "string" && value.trim()) {
      const parsed = Number(value);
      if (Number.isFinite(parsed)) return parsed;
    }
  }
  return 0;
}

function pickOptionalNumber(record: RawRecord, keys: readonly string[]): number | undefined {
  return keys.some((key) => record[key] !== undefined) ? pickNumber(record, keys) : undefined;
}

function normalizeSummary(value: unknown): ReportSummary {
  const record = asRecord(value);
  const emailMetrics = {
    delivered: pickOptionalNumber(record, ["delivered", "delivered_count"]),
    bounced: pickOptionalNumber(record, ["bounced", "bounce_count"]),
    complained: pickOptionalNumber(record, ["complained", "complaint_count"]),
    suppressed: pickOptionalNumber(record, ["suppressed", "suppressed_count"]),
    delivery_unknown: pickOptionalNumber(record, ["delivery_unknown", "unknown_count"]),
  };

  return {
    prospected: pickNumber(record, SUMMARY_KEYS.prospected),
    replies: pickNumber(record, SUMMARY_KEYS.replies),
    reply_rate: pickNumber(record, SUMMARY_KEYS.reply_rate),
    clinic_accounts: pickNumber(record, SUMMARY_KEYS.clinic_accounts),
    conversion_rate: pickNumber(record, SUMMARY_KEYS.conversion_rate),
    ...Object.fromEntries(
      Object.entries(emailMetrics).filter(([, metric]) => metric !== undefined),
    ),
  };
}

function normalizeOptions(value: unknown, keyAliases: string[]): ReportOption[] {
  const source = asRecord(value);
  const raw =
    keyAliases.map((key) => source[key]).find((entry) => Array.isArray(entry)) ??
    (Array.isArray(value) ? value : []);

  return asArray(raw)
    .map((entry) => {
      if (typeof entry === "string") {
        const trimmed = entry.trim();
        return trimmed ? { id: trimmed, name: trimmed } : null;
      }

      const record = asRecord(entry);
      const id = pickString(record, ["id", "value", "agent_id", "device_id", "campaign_id"]);
      const name = pickString(record, [
        "name",
        "label",
        "title",
        "agent_name",
        "device_name",
        "campaign_name",
      ]);

      if (!id && !name) return null;
      return { id: id || name, name: name || id };
    })
    .filter((entry): entry is ReportOption => Boolean(entry));
}

function normalizeStringOptions(value: unknown, keyAliases: string[]): string[] {
  const source = asRecord(value);
  const raw =
    keyAliases.map((key) => source[key]).find((entry) => Array.isArray(entry)) ??
    (Array.isArray(value) ? value : []);

  return Array.from(
    new Set(
      asArray(raw)
        .map((entry) => {
          if (typeof entry === "string") return entry.trim();
          const record = asRecord(entry);
          return pickString(record, [
            "value",
            "label",
            "name",
            "status",
            "state",
            "ddd",
            "macro_region",
          ]);
        })
        .filter(Boolean),
    ),
  );
}

function normalizeDailyPoint(value: unknown): DailyPoint {
  const record = asRecord(value);
  return {
    date: pickString(record, ["date", "day", "bucket", "period"], ""),
    ...normalizeSummary(record),
  };
}

function normalizeAgentRow(value: unknown): AgentReportRow {
  const record = asRecord(value);
  return {
    agent_id: pickString(record, ["agent_id", "id"], ""),
    agent_name: pickString(record, ["agent_name", "name", "agent"], "Sem agente"),
    device_id: pickNullableString(record, ["device_id"]),
    device_name: pickNullableString(record, ["device_name"]),
    ...normalizeSummary(record),
  };
}

function normalizeCampaignRow(value: unknown): CampaignReportRow {
  const record = asRecord(value);
  return {
    campaign_id: pickString(record, ["campaign_id", "id"], ""),
    campaign_name: pickString(record, ["campaign_name", "name", "title"], "Sem campanha"),
    ...normalizeSummary(record),
  };
}

function buildGeographyLabel(record: RawRecord): string {
  const explicit = pickString(record, ["geography_label", "label", "name", "geography"]);
  if (explicit) return explicit;

  const parts = [
    pickNullableString(record, ["macro_region"]),
    pickNullableString(record, ["state"]),
    pickNullableString(record, ["ddd"]),
  ].filter(Boolean);

  return parts.length > 0 ? parts.join(" / ") : "Sem geografia";
}

function normalizeGeographyRow(value: unknown): GeographyReportRow {
  const record = asRecord(value);
  return {
    geography_label: buildGeographyLabel(record),
    ddd: pickNullableString(record, ["ddd"]),
    state: pickNullableString(record, ["state"]),
    macro_region: pickNullableString(record, ["macro_region"]),
    ...normalizeSummary(record),
  };
}

function normalizeFilteredRecord(value: unknown): FilteredReportRecord {
  const record = asRecord(value);
  return {
    campaign_name: pickString(record, ["campaign_name"], "Sem campanha"),
    agent_name: pickString(record, ["agent_name"], "Sem agente"),
    device_name: pickNullableString(record, ["device_name"]),
    status: pickString(record, ["status"], "Não identificado"),
    event_at: pickNullableString(record, ["event_at"]),
    ddd: pickString(record, ["ddd"], "Não identificado"),
    state: pickString(record, ["state"], "Não identificado"),
    macro_region: pickString(record, ["macro_region"], "Não identificado"),
  };
}

function normalizeFilterOptions(value: unknown): ReportFilterOptions {
  const record = asRecord(value);
  const statuses = normalizeStringOptions(record, ["statuses", "status_options"]);
  return {
    agents: normalizeOptions(record, ["agents", "agent_options"]),
    devices: normalizeOptions(record, ["devices", "device_options"]),
    campaigns: normalizeOptions(record, ["campaigns", "campaign_options"]),
    statuses: statuses.length > 0 ? statuses : REPORT_STATUSES,
    ddds: normalizeStringOptions(record, ["ddds", "ddd_options"]),
    states: normalizeStringOptions(record, ["states", "state_options"]),
    macroRegions: normalizeStringOptions(record, [
      "macro_regions",
      "macroRegions",
      "macro_region_options",
    ]),
  };
}

export function normalizeOperationalReportPayload(payload: unknown): OperationalReportData {
  const record = asRecord(payload);
  const summary = record.summary ? normalizeSummary(record.summary) : null;
  const summaryRecord = asRecord(record.summary);

  return {
    summary,
    daily: asArray(record.daily)
      .map(normalizeDailyPoint)
      .filter((entry) => Boolean(entry.date)),
    byAgent: asArray(record.by_agent).map(normalizeAgentRow),
    byCampaign: asArray(record.by_campaign).map(normalizeCampaignRow),
    byGeography: asArray(record.by_geography).map(normalizeGeographyRow),
    filteredRecords: asArray(record.filtered_records).map(normalizeFilteredRecord),
    recordsTruncated: record.records_truncated === true,
    filterOptions: normalizeFilterOptions(record.filter_options),
    historicalEstimatedCount:
      pickNumber(summaryRecord, ["historical_estimated_count", "estimated_count"]) ||
      pickNumber(record, ["historical_estimated_count", "estimated_count"]),
  };
}

export function serializeReportFilters(filters: ReportFilters) {
  const range = getPeriodRange(filters);
  const payload: Record<string, Json> = {
    channel: filters.channel,
    period: filters.period,
    from: range.from.toISOString(),
    to: range.to.toISOString(),
  };

  if (filters.agentId && filters.agentId !== "all") payload.agent_id = filters.agentId;
  if (filters.deviceId && filters.deviceId !== "all") payload.device_id = filters.deviceId;
  if (filters.campaignId && filters.campaignId !== "all") payload.campaign_id = filters.campaignId;
  if (filters.statuses.length > 0) payload.statuses = filters.statuses;

  const ddd = filters.ddd?.trim();
  if (ddd) payload.ddd = ddd;

  const state = filters.state?.trim();
  if (state) payload.state = state;

  const macroRegion = filters.macroRegion?.trim();
  if (macroRegion) payload.macro_region = macroRegion;

  if (filters.campaignCategory) payload.category = filters.campaignCategory;

  return payload;
}

const reportRpcInvoker: RpcInvoker = (fn, args) => evaRpc(fn, args);

export async function fetchOperationalReport(
  filters: ReportFilters,
  empresaId: string | null | undefined,
  rpcInvoker: RpcInvoker = reportRpcInvoker,
): Promise<OperationalReportData> {
  const rpc =
    filters.channel === "email" ? "get_email_operational_report" : "get_operational_report";
  if (filters.channel !== "email" && !empresaId) {
    throw new Error("empresa_context_required");
  }

  const args = {
    p_filters: serializeReportFilters(filters),
    ...(filters.channel === "email" ? {} : { p_empresa_id: empresaId! }),
  };
  const { data, error } = await rpcInvoker(rpc, args);

  if (error) throw error;
  return normalizeOperationalReportPayload(data);
}

export function useReports(filters: ReportFilters): UseReportsResult {
  const runtime = useEvaV11Runtime();
  const empresaId = runtime.data?.empresaId;
  const [report, setReport] = useState<OperationalReportData>(createEmptyReportData);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState<Error | null>(null);
  const requestFilters = useMemo<ReportFilters>(
    () => ({
      channel: filters.channel,
      period: filters.period,
      from: filters.from,
      to: filters.to,
      agentId: filters.agentId,
      deviceId: filters.deviceId,
      campaignId: filters.campaignId,
      statuses: filters.statuses,
      ddd: filters.ddd,
      state: filters.state,
      macroRegion: filters.macroRegion,
      campaignCategory: filters.campaignCategory,
    }),
    [
      filters.agentId,
      filters.campaignCategory,
      filters.campaignId,
      filters.channel,
      filters.ddd,
      filters.deviceId,
      filters.from,
      filters.macroRegion,
      filters.period,
      filters.state,
      filters.statuses,
      filters.to,
    ],
  );

  useEffect(() => {
    let cancelled = false;

    (async () => {
      if (filters.channel !== "email" && runtime.isLoading) return;
      setLoading(true);
      setError(null);

      try {
        const nextReport = await fetchOperationalReport(requestFilters, empresaId);
        if (!cancelled) {
          setReport(nextReport);
          setLoading(false);
        }
      } catch (cause) {
        const nextError =
          cause instanceof Error ? cause : new Error("Falha ao carregar o relatorio operacional.");
        console.error("[reports] get_operational_report failed", nextError);

        if (!cancelled) {
          setReport(createEmptyReportData());
          setError(nextError);
          setLoading(false);
        }
      }
    })();

    return () => {
      cancelled = true;
    };
  }, [empresaId, requestFilters, runtime.isLoading]);

  return {
    ...report,
    rows: report.byAgent,
    totals: report.summary,
    agents: report.filterOptions.agents,
    devices: report.filterOptions.devices,
    campaigns: report.filterOptions.campaigns,
    statuses: report.filterOptions.statuses,
    ddds: report.filterOptions.ddds,
    states: report.filterOptions.states,
    macroRegions: report.filterOptions.macroRegions,
    loading,
    error,
  };
}
