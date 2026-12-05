import jsPDF from "jspdf";
import type { ReportExportData, ReportExportMeta } from "@/lib/reportsExport";

const logoUrl = "/brand/eva/logo-eva-blue.png";

const BRAND = {
  aqua: [0, 165, 189] as [number, number, number],
  aquaLight: [49, 200, 206] as [number, number, number],
  dark: [6, 23, 44] as [number, number, number],
  muted: [75, 99, 117] as [number, number, number],
  line: [202, 218, 226] as [number, number, number],
};

function formatPercent(value: number): string {
  return `${value}%`;
}

function formatMetric(value: number): string {
  return new Intl.NumberFormat("pt-BR").format(value);
}

async function loadLogoDataUrl(): Promise<string | null> {
  try {
    const response = await fetch(logoUrl);
    const blob = await response.blob();
    return await new Promise((resolve) => {
      const reader = new FileReader();
      reader.onloadend = () => resolve(reader.result as string);
      reader.onerror = () => resolve(null);
      reader.readAsDataURL(blob);
    });
  } catch {
    return null;
  }
}

function addTable(
  pdf: jsPDF,
  title: string,
  columns: string[],
  rows: string[][],
  y: number,
  pageWidth: number,
  pageHeight: number,
  margin: number,
) {
  let cursorY = y;
  const tableWidth = pageWidth - margin * 2;
  const colWidth = tableWidth / columns.length;
  const rowHeight = 6;

  const ensureSpace = (needed: number) => {
    if (cursorY + needed <= pageHeight - margin) return;
    pdf.addPage();
    cursorY = margin;
  };

  ensureSpace(14);
  pdf.setFont("helvetica", "bold");
  pdf.setFontSize(11);
  pdf.setTextColor(...BRAND.dark);
  pdf.text(title, margin, cursorY);
  cursorY += 5;

  ensureSpace(rowHeight * 2);
  pdf.setFillColor(...BRAND.aqua);
  pdf.rect(margin, cursorY, tableWidth, rowHeight, "F");
  pdf.setTextColor(255, 255, 255);
  pdf.setFontSize(8);
  columns.forEach((column, index) => {
    pdf.text(column, margin + colWidth * index + 1.5, cursorY + 4);
  });
  cursorY += rowHeight;

  pdf.setTextColor(...BRAND.dark);
  pdf.setFont("helvetica", "normal");

  rows.forEach((row, rowIndex) => {
    ensureSpace(rowHeight + 1);
    if (rowIndex % 2 === 0) {
      pdf.setFillColor(248, 249, 252);
      pdf.rect(margin, cursorY, tableWidth, rowHeight, "F");
    }

    row.forEach((value, index) => {
      const x = margin + colWidth * index + 1.5;
      const text = pdf.splitTextToSize(String(value), colWidth - 3);
      pdf.text(text, x, cursorY + 4);
    });

    pdf.setDrawColor(...BRAND.line);
    pdf.line(margin, cursorY + rowHeight, margin + tableWidth, cursorY + rowHeight);
    cursorY += rowHeight;
  });

  return cursorY + 6;
}

function addRankingBars(
  pdf: jsPDF,
  rows: Array<{ label: string; value: number }>,
  y: number,
  pageWidth: number,
  pageHeight: number,
  margin: number,
) {
  const ranked = rows
    .filter((row) => row.value > 0)
    .sort((left, right) => right.value - left.value)
    .slice(0, 5);

  if (ranked.length === 0) return y;
  if (y + ranked.length * 10 + 20 > pageHeight - margin) {
    pdf.addPage();
    y = margin;
  }

  pdf.setFont("helvetica", "bold");
  pdf.setFontSize(11);
  pdf.setTextColor(...BRAND.dark);
  pdf.text("Ranking de campanhas por prospectados", margin, y);
  y += 8;

  const max = Math.max(...ranked.map((row) => row.value));
  const barStart = margin + 54;
  const barWidth = pageWidth - margin - barStart - 18;

  ranked.forEach((row) => {
    pdf.setFont("helvetica", "normal");
    pdf.setFontSize(8);
    pdf.setTextColor(...BRAND.dark);
    pdf.text(pdf.splitTextToSize(row.label, 50)[0] ?? "", margin, y + 3.5);
    pdf.setFillColor(224, 238, 242);
    pdf.roundedRect(barStart, y, barWidth, 5, 2, 2, "F");
    pdf.setFillColor(...BRAND.aqua);
    pdf.roundedRect(barStart, y, Math.max(2, (row.value / max) * barWidth), 5, 2, 2, "F");
    pdf.setTextColor(...BRAND.muted);
    pdf.text(formatMetric(row.value), pageWidth - margin, y + 3.5, { align: "right" });
    y += 9;
  });

  return y + 6;
}

export async function exportOverviewPDF(
  data: ReportExportData,
  meta: ReportExportMeta,
  filename = `relatorio-operacional-${new Date().toISOString().slice(0, 10)}.pdf`,
) {
  const pdf = new jsPDF({ orientation: "portrait", unit: "mm", format: "a4" });
  const pageWidth = pdf.internal.pageSize.getWidth();
  const pageHeight = pdf.internal.pageSize.getHeight();
  const margin = 15;
  let y = margin;

  const generatedAt = new Date().toLocaleString("pt-BR");
  const logoData = await loadLogoDataUrl();

  pdf.setFillColor(...BRAND.aqua);
  pdf.rect(0, 0, pageWidth / 2, 3, "F");
  pdf.setFillColor(...BRAND.aquaLight);
  pdf.rect(pageWidth / 2, 0, pageWidth / 2, 3, "F");

  if (logoData) {
    try {
      pdf.addImage(logoData, "PNG", margin, 8, 38, 12);
    } catch {
      // Ignore logo rendering failures.
    }
  }

  pdf.setFont("helvetica", "bold");
  pdf.setFontSize(16);
  pdf.setTextColor(...BRAND.dark);
  pdf.text("Relatorio operacional", pageWidth - margin, 13, { align: "right" });

  pdf.setFont("helvetica", "normal");
  pdf.setFontSize(9);
  pdf.setTextColor(...BRAND.muted);
  pdf.text(`Gerado em ${generatedAt}`, pageWidth - margin, 19, { align: "right" });

  y = 34;
  pdf.setFont("helvetica", "bold");
  pdf.setFontSize(11);
  pdf.setTextColor(...BRAND.dark);
  pdf.text("Filtros aplicados", margin, y);
  y += 6;

  pdf.setFont("helvetica", "normal");
  pdf.setFontSize(9);
  [
    `Canal: ${meta.channelLabel}`,
    `Periodo: ${meta.periodLabel}`,
    `Agente: ${meta.agentLabel}`,
    `Dispositivo: ${meta.deviceLabel}`,
    `Campanha: ${meta.campaignLabel}`,
    `Status: ${meta.statusesLabel}`,
    `DDD: ${meta.dddLabel}`,
    `Estado: ${meta.stateLabel}`,
    `Macro regiao: ${meta.macroRegionLabel}`,
  ].forEach((line) => {
    pdf.text(line, margin, y);
    y += 4.5;
  });

  y += 3;
  const summary = data.summary;
  y = addTable(
    pdf,
    "Resumo",
    ["Indicador", "Valor"],
    [
      ["Prospectados", formatMetric(summary?.prospected ?? 0)],
      ["Respostas", formatMetric(summary?.replies ?? 0)],
      ["% Resposta", formatPercent(summary?.reply_rate ?? 0)],
      ["Contas criadas pela IA", formatMetric(summary?.clinic_accounts ?? 0)],
      ["% Conversao", formatPercent(summary?.conversion_rate ?? 0)],
      ["Base historica estimada", formatMetric(data.historicalEstimatedCount)],
    ],
    y,
    pageWidth,
    pageHeight,
    margin,
  );

  y = addRankingBars(
    pdf,
    data.byCampaign.map((row) => ({ label: row.campaign_name, value: row.prospected })),
    y,
    pageWidth,
    pageHeight,
    margin,
  );

  y = addTable(
    pdf,
    "Campanhas",
    ["Campanha", "Prospectados", "Respostas", "% Resp.", "Contas", "% Conv."],
    data.byCampaign.map((row) => [
      row.campaign_name,
      formatMetric(row.prospected),
      formatMetric(row.replies),
      formatPercent(row.reply_rate),
      formatMetric(row.clinic_accounts),
      formatPercent(row.conversion_rate),
    ]),
    y,
    pageWidth,
    pageHeight,
    margin,
  );

  y = addTable(
    pdf,
    "Geografia",
    ["Geografia", "Prospect.", "Resp.", "% Resp.", "Contas", "% Conv."],
    data.byGeography.map((row) => [
      row.geography_label,
      formatMetric(row.prospected),
      formatMetric(row.replies),
      formatPercent(row.reply_rate),
      formatMetric(row.clinic_accounts),
      formatPercent(row.conversion_rate),
    ]),
    y,
    pageWidth,
    pageHeight,
    margin,
  );

  y = addTable(
    pdf,
    "Agentes",
    ["Agente", "Dispositivo", "Prospect.", "Resp.", "Contas", "% Conv."],
    data.byAgent.map((row) => [
      row.agent_name,
      row.device_name ?? "-",
      formatMetric(row.prospected),
      formatMetric(row.replies),
      formatMetric(row.clinic_accounts),
      formatPercent(row.conversion_rate),
    ]),
    y,
    pageWidth,
    pageHeight,
    margin,
  );

  addTable(
    pdf,
    "Dados filtrados",
    ["Data", "Prospect.", "Resp.", "Contas", "% Conv."],
    data.daily.map((row) => [
      row.date,
      formatMetric(row.prospected),
      formatMetric(row.replies),
      formatMetric(row.clinic_accounts),
      formatPercent(row.conversion_rate),
    ]),
    y,
    pageWidth,
    pageHeight,
    margin,
  );

  const totalPages = pdf.getNumberOfPages();
  for (let page = 1; page <= totalPages; page += 1) {
    pdf.setPage(page);
    pdf.setDrawColor(...BRAND.line);
    pdf.line(margin, pageHeight - 12, pageWidth - margin, pageHeight - 12);
    pdf.setFont("helvetica", "normal");
    pdf.setFontSize(8);
    pdf.setTextColor(...BRAND.muted);
    pdf.text(`Pagina ${page} de ${totalPages}`, pageWidth - margin, pageHeight - 7, {
      align: "right",
    });
  }

  pdf.save(filename);
}
