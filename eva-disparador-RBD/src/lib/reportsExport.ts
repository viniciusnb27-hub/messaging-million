import type * as XLSXTypes from "xlsx";
import type {
  AgentReportRow,
  CampaignReportRow,
  DailyPoint,
  FilteredReportRecord,
  GeographyReportRow,
  ReportSummary,
} from "@/hooks/useReports";

export interface ReportExportMeta {
  channelLabel: string;
  periodLabel: string;
  agentLabel: string;
  deviceLabel: string;
  campaignLabel: string;
  statusesLabel: string;
  dddLabel: string;
  stateLabel: string;
  macroRegionLabel: string;
}

export interface ReportExportData {
  summary: ReportSummary | null;
  daily: DailyPoint[];
  byAgent: AgentReportRow[];
  byCampaign: CampaignReportRow[];
  byGeography: GeographyReportRow[];
  filteredRecords: FilteredReportRecord[];
  recordsTruncated: boolean;
  historicalEstimatedCount: number;
}

function escapeCsvCell(value: unknown): string {
  const text = String(value ?? "");
  return /[",;\n]/.test(text) ? `"${text.replace(/"/g, '""')}"` : text;
}

function formatPercent(value: number): string {
  return `${value}%`;
}

function buildSummaryRows(summary: ReportSummary | null, historicalEstimatedCount: number) {
  return [
    { indicador: "Prospectados", valor: summary?.prospected ?? 0 },
    { indicador: "Respostas", valor: summary?.replies ?? 0 },
    { indicador: "% Resposta", valor: formatPercent(summary?.reply_rate ?? 0) },
    { indicador: "Contas criadas pela IA", valor: summary?.clinic_accounts ?? 0 },
    { indicador: "% Conversao", valor: formatPercent(summary?.conversion_rate ?? 0) },
    { indicador: "Base historica estimada", valor: historicalEstimatedCount },
  ];
}

function buildFilterRows(meta: ReportExportMeta) {
  return [
    ["Canal", meta.channelLabel],
    ["Periodo", meta.periodLabel],
    ["Agente", meta.agentLabel],
    ["Dispositivo", meta.deviceLabel],
    ["Campanha", meta.campaignLabel],
    ["Status", meta.statusesLabel],
    ["DDD", meta.dddLabel],
    ["Estado", meta.stateLabel],
    ["Macro regiao", meta.macroRegionLabel],
  ];
}

function buildAgentRows(rows: AgentReportRow[]) {
  return rows.map((row) => ({
    agente: row.agent_name,
    dispositivo: row.device_name ?? "",
    prospectados: row.prospected,
    respostas: row.replies,
    percentual_resposta: row.reply_rate,
    contas_criadas_ia: row.clinic_accounts,
    percentual_conversao: row.conversion_rate,
  }));
}

function buildCampaignRows(rows: CampaignReportRow[]) {
  return rows.map((row) => ({
    campanha: row.campaign_name,
    prospectados: row.prospected,
    respostas: row.replies,
    percentual_resposta: row.reply_rate,
    contas_criadas_ia: row.clinic_accounts,
    percentual_conversao: row.conversion_rate,
  }));
}

function buildGeographyRows(rows: GeographyReportRow[]) {
  return rows.map((row) => ({
    geografia: row.geography_label,
    ddd: row.ddd ?? "",
    estado: row.state ?? "",
    macro_regiao: row.macro_region ?? "",
    prospectados: row.prospected,
    respostas: row.replies,
    percentual_resposta: row.reply_rate,
    contas_criadas_ia: row.clinic_accounts,
    percentual_conversao: row.conversion_rate,
  }));
}

function buildDailyRows(rows: DailyPoint[]) {
  return rows.map((row) => ({
    data: row.date,
    prospectados: row.prospected,
    respostas: row.replies,
    percentual_resposta: row.reply_rate,
    contas_criadas_ia: row.clinic_accounts,
    percentual_conversao: row.conversion_rate,
  }));
}

function buildFilteredRecordRows(rows: FilteredReportRecord[]) {
  return rows.map((row) => ({
    evento: row.event_at ?? "",
    campanha: row.campaign_name,
    agente: row.agent_name,
    dispositivo: row.device_name ?? "",
    status: row.status,
    ddd: row.ddd,
    estado: row.state,
    macro_regiao: row.macro_region,
  }));
}

export function buildReportCsvContent(data: ReportExportData, meta: ReportExportMeta): string {
  const sections: Array<Array<string | number>> = [];

  sections.push(["Resumo"]);
  sections.push(["Indicador", "Valor"]);
  for (const row of buildSummaryRows(data.summary, data.historicalEstimatedCount)) {
    sections.push([row.indicador, row.valor]);
  }

  sections.push([]);
  sections.push(["Filtros"]);
  sections.push(["Campo", "Valor"]);
  for (const row of buildFilterRows(meta)) {
    sections.push(row);
  }

  sections.push([]);
  sections.push(["Campanhas"]);
  sections.push([
    "Campanha",
    "Prospectados",
    "Respostas",
    "% Resposta",
    "Contas criadas (IA)",
    "% Conversao",
  ]);
  for (const row of buildCampaignRows(data.byCampaign)) {
    sections.push([
      row.campanha,
      row.prospectados,
      row.respostas,
      formatPercent(row.percentual_resposta),
      row.contas_criadas_ia,
      formatPercent(row.percentual_conversao),
    ]);
  }

  sections.push([]);
  sections.push(["Geografia"]);
  sections.push([
    "Geografia",
    "DDD",
    "Estado",
    "Macro regiao",
    "Prospectados",
    "Respostas",
    "% Resposta",
    "Contas criadas (IA)",
    "% Conversao",
  ]);
  for (const row of buildGeographyRows(data.byGeography)) {
    sections.push([
      row.geografia,
      row.ddd,
      row.estado,
      row.macro_regiao,
      row.prospectados,
      row.respostas,
      formatPercent(row.percentual_resposta),
      row.contas_criadas_ia,
      formatPercent(row.percentual_conversao),
    ]);
  }

  sections.push([]);
  sections.push(["Agentes"]);
  sections.push([
    "Agente",
    "Dispositivo",
    "Prospectados",
    "Respostas",
    "% Resposta",
    "Contas criadas (IA)",
    "% Conversao",
  ]);
  for (const row of buildAgentRows(data.byAgent)) {
    sections.push([
      row.agente,
      row.dispositivo,
      row.prospectados,
      row.respostas,
      formatPercent(row.percentual_resposta),
      row.contas_criadas_ia,
      formatPercent(row.percentual_conversao),
    ]);
  }

  sections.push([]);
  sections.push(["Serie diaria"]);
  sections.push([
    "Data",
    "Prospectados",
    "Respostas",
    "% Resposta",
    "Contas criadas (IA)",
    "% Conversao",
  ]);
  for (const row of buildDailyRows(data.daily)) {
    sections.push([
      row.data,
      row.prospectados,
      row.respostas,
      formatPercent(row.percentual_resposta),
      row.contas_criadas_ia,
      formatPercent(row.percentual_conversao),
    ]);
  }

  sections.push([]);
  sections.push(["Dados filtrados"]);
  sections.push([
    "Evento",
    "Campanha",
    "Agente",
    "Dispositivo",
    "Status",
    "DDD",
    "Estado",
    "Macro regiao",
  ]);
  for (const row of buildFilteredRecordRows(data.filteredRecords)) {
    sections.push([
      row.evento,
      row.campanha,
      row.agente,
      row.dispositivo,
      row.status,
      row.ddd,
      row.estado,
      row.macro_regiao,
    ]);
  }

  if (data.recordsTruncated) {
    sections.push(["Aviso", "Dados filtrados limitados aos primeiros 10.000 registros."]);
  }

  return `\uFEFF${sections.map((row) => row.map(escapeCsvCell).join(";")).join("\n")}`;
}

export async function buildReportWorkbook(
  data: ReportExportData,
  meta: ReportExportMeta,
): Promise<XLSXTypes.WorkBook> {
  // xlsx é pesado: só baixa quando alguém exporta a planilha.
  const XLSX = await import("xlsx");
  const workbook = XLSX.utils.book_new();

  const summarySheet = XLSX.utils.aoa_to_sheet([
    ["Resumo"],
    ["Indicador", "Valor"],
    ...buildSummaryRows(data.summary, data.historicalEstimatedCount).map((row) => [
      row.indicador,
      row.valor,
    ]),
    [],
    ["Filtros"],
    ["Campo", "Valor"],
    ...buildFilterRows(meta),
  ]);

  XLSX.utils.book_append_sheet(workbook, summarySheet, "Resumo");
  XLSX.utils.book_append_sheet(
    workbook,
    XLSX.utils.json_to_sheet(buildCampaignRows(data.byCampaign)),
    "Campanhas",
  );
  XLSX.utils.book_append_sheet(
    workbook,
    XLSX.utils.json_to_sheet(buildGeographyRows(data.byGeography)),
    "Geografia",
  );
  XLSX.utils.book_append_sheet(
    workbook,
    XLSX.utils.json_to_sheet(buildAgentRows(data.byAgent)),
    "Agentes",
  );
  XLSX.utils.book_append_sheet(
    workbook,
    XLSX.utils.json_to_sheet(buildDailyRows(data.daily)),
    "Serie diária",
  );
  XLSX.utils.book_append_sheet(
    workbook,
    XLSX.utils.json_to_sheet(buildFilteredRecordRows(data.filteredRecords)),
    "Dados filtrados",
  );

  return workbook;
}

export function exportReportCSV(
  data: ReportExportData,
  meta: ReportExportMeta,
  filename = "relatorio-operacional.csv",
) {
  const csv = buildReportCsvContent(data, meta);
  const blob = new Blob([csv], { type: "text/csv;charset=utf-8;" });
  const url = URL.createObjectURL(blob);
  const anchor = document.createElement("a");
  anchor.href = url;
  anchor.download = filename;
  anchor.click();
  URL.revokeObjectURL(url);
}

export async function exportReportXLSX(
  data: ReportExportData,
  meta: ReportExportMeta,
  filename = "relatorio-operacional.xlsx",
) {
  const XLSX = await import("xlsx");
  const workbook = await buildReportWorkbook(data, meta);
  XLSX.writeFile(workbook, filename, { compression: true });
}
