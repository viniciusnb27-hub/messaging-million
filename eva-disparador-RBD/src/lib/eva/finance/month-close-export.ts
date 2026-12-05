/**
 * Fechamento do mês (rodada da noite, item 15): tipos do relatório
 * `eva_finance_month_close_report` e a exportação para o contador em planilha (CSV) e PDF.
 *
 * O CSV usa ";" e vírgula decimal (Excel em português abre direto) e começa com BOM para
 * manter os acentos. Nada aqui tem nome, CPF ou telefone: só números de contrato e ids.
 */

export type MonthCloseKind = "MENSALIDADE" | "ANUAL" | "UPGRADE" | "POS_PAGO";

export type MonthCloseLine = {
  paymentId: string;
  paidOn: string;
  provider: string | null;
  contractId: string | null;
  contractNumber: string | null;
  kind: MonthCloseKind;
  grossCents: number;
  taxCents: number;
  feeCents: number;
  netCents: number;
};

export type MonthCloseDre = {
  grossRevenueCents: number;
  reversalsCents: number;
  taxCents: number;
  netRevenueCents: number;
  providerFeesCents: number;
  lsxCostCents: number | null;
  marginCents: number;
  franchiseShareCents: number;
  resultCents: number;
};

export type MonthCloseReport = {
  periodMonth: string;
  periodEnd: string;
  monthEnded: boolean;
  dre: MonthCloseDre;
  counts: { payments: number; reversals: number; coveredLives: number };
  byKind: Partial<Record<MonthCloseKind, { count: number; grossCents: number }>>;
  references: { lsxCostPerLifeCents: number | null; lsxVersion: string | null };
  franchise: {
    totals: { receivedCents: number; shareCents: number; excludedShareCents: number };
    units: Array<{
      businessUnitId: string;
      code: string;
      name: string;
      totals: { receivedCents: number; shareCents: number };
    }>;
  } | null;
  ledgerDre: { grossRevenueCents?: number } | null;
  ledgerDifferenceCents: number | null;
  lines: MonthCloseLine[];
  closed: { id: string; version: number; closedAt: string; sha256: string } | null;
  closeEnabled: boolean;
  externalEffects: false;
};

export const KIND_LABELS: Record<MonthCloseKind, string> = {
  MENSALIDADE: "Mensalidade",
  ANUAL: "Plano anual",
  UPGRADE: "Troca de plano",
  POS_PAGO: "Pós-pago",
};

const MONTHS = [
  "janeiro",
  "fevereiro",
  "março",
  "abril",
  "maio",
  "junho",
  "julho",
  "agosto",
  "setembro",
  "outubro",
  "novembro",
  "dezembro",
];

/** "2026-09-01" → "setembro de 2026". */
export function monthLabel(periodMonth: string): string {
  const [year, month] = periodMonth.split("-").map(Number);
  return `${MONTHS[(month || 1) - 1]} de ${year}`;
}

/** Centavos → "1.234,56" (sem símbolo, para planilha). */
export function centsToDecimal(cents: number | null | undefined): string {
  const value = (cents ?? 0) / 100;
  return value.toLocaleString("pt-BR", { minimumFractionDigits: 2, maximumFractionDigits: 2 });
}

/** Centavos → "R$ 1.234,56". */
export function centsToBRL(cents: number | null | undefined): string {
  return ((cents ?? 0) / 100).toLocaleString("pt-BR", { style: "currency", currency: "BRL" });
}

/** "2026-09-10" → "10/09/2026". */
function dateBR(iso: string): string {
  const [y, m, d] = iso.slice(0, 10).split("-");
  return `${d}/${m}/${y}`;
}

/** Linhas da DRE simples, na ordem do relatório (sinal negativo para as deduções). */
export function dreRows(
  report: MonthCloseReport,
): Array<{ label: string; cents: number | null; total?: boolean }> {
  const d = report.dre;
  return [
    { label: "Receita bruta (pagamentos confirmados)", cents: d.grossRevenueCents },
    { label: "(−) Estornos", cents: -d.reversalsCents },
    { label: "(−) Impostos (provisão)", cents: -d.taxCents },
    { label: "Receita líquida", cents: d.netRevenueCents, total: true },
    { label: "(−) Taxas do Asaas", cents: -d.providerFeesCents },
    {
      label: "(−) Custo LSX (referência)",
      cents: d.lsxCostCents === null ? null : -d.lsxCostCents,
    },
    { label: "Margem", cents: d.marginCents, total: true },
    { label: "(−) Repasse das franquias (30%)", cents: -d.franchiseShareCents },
    { label: "Resultado do mês", cents: d.resultCents, total: true },
  ];
}

const BOM = String.fromCharCode(0xfeff);

function csvCell(value: string): string {
  return /[";\n\r]/.test(value) ? `"${value.replace(/"/g, '""')}"` : value;
}

function csvRow(cells: string[]): string {
  return cells.map(csvCell).join(";");
}

/** Planilha do contador: DRE simples, repasse por revenda e uma linha por pagamento. */
export function buildMonthCloseCsv(report: MonthCloseReport): string {
  const rows: string[] = [];
  rows.push(csvRow([`Fechamento de ${monthLabel(report.periodMonth)}`]));
  rows.push(
    csvRow([
      report.closed
        ? `Fechado (versão ${report.closed.version}) em ${dateBR(report.closed.closedAt)}`
        : "Prévia (mês ainda não fechado)",
    ]),
  );
  rows.push("");
  rows.push(csvRow(["DRE simples", "Valor (R$)"]));
  for (const row of dreRows(report)) {
    rows.push(
      csvRow([row.label, row.cents === null ? "sem referência" : centsToDecimal(row.cents)]),
    );
  }
  rows.push("");
  if (report.franchise && report.franchise.units.length > 0) {
    rows.push(csvRow(["Repasse por revenda", "Recebido (R$)", "Repasse (R$)"]));
    for (const unit of report.franchise.units) {
      rows.push(
        csvRow([
          unit.name,
          centsToDecimal(unit.totals.receivedCents),
          centsToDecimal(unit.totals.shareCents),
        ]),
      );
    }
    rows.push("");
  }
  rows.push(
    csvRow([
      "Data",
      "Contrato",
      "Tipo",
      "Bruto (R$)",
      "Imposto (R$)",
      "Taxa (R$)",
      "Líquido (R$)",
      "Pagamento",
    ]),
  );
  for (const line of report.lines) {
    rows.push(
      csvRow([
        dateBR(line.paidOn),
        line.contractNumber ?? "",
        KIND_LABELS[line.kind] ?? line.kind,
        centsToDecimal(line.grossCents),
        centsToDecimal(line.taxCents),
        centsToDecimal(line.feeCents),
        centsToDecimal(line.netCents),
        line.paymentId,
      ]),
    );
  }
  return `${BOM}${rows.join("\r\n")}\r\n`;
}

export function monthCloseFileName(report: MonthCloseReport, extension: "csv" | "pdf"): string {
  return `fechamento-${report.periodMonth.slice(0, 7)}.${extension}`;
}

/** PDF de uma ou mais páginas com a DRE, o repasse por revenda e as linhas. */
export async function buildMonthClosePdf(report: MonthCloseReport): Promise<Blob> {
  const { default: jsPDF } = await import("jspdf");
  const pdf = new jsPDF({ unit: "mm", format: "a4" });
  const margin = 14;
  const width = pdf.internal.pageSize.getWidth();
  const height = pdf.internal.pageSize.getHeight();
  let y = margin;
  const line = (text: string, opts: { bold?: boolean; size?: number; right?: string } = {}) => {
    if (y > height - margin) {
      pdf.addPage();
      y = margin;
    }
    pdf.setFont("helvetica", opts.bold ? "bold" : "normal");
    pdf.setFontSize(opts.size ?? 10);
    pdf.text(text, margin, y);
    if (opts.right !== undefined) pdf.text(opts.right, width - margin, y, { align: "right" });
    y += (opts.size ?? 10) * 0.5 + 1.5;
  };

  line(`Fechamento de ${monthLabel(report.periodMonth)}`, { bold: true, size: 16 });
  line(
    report.closed
      ? `Fechado (versão ${report.closed.version}) em ${dateBR(report.closed.closedAt)}`
      : "Prévia: o mês ainda não foi fechado",
    { size: 9 },
  );
  y += 3;
  line("DRE simples", { bold: true, size: 12 });
  for (const row of dreRows(report)) {
    line(row.label, {
      bold: row.total,
      right: row.cents === null ? "sem referência" : centsToBRL(row.cents),
    });
  }
  y += 3;
  if (report.franchise && report.franchise.units.length > 0) {
    line("Repasse por revenda", { bold: true, size: 12 });
    for (const unit of report.franchise.units) {
      line(unit.name, { right: centsToBRL(unit.totals.shareCents) });
    }
    y += 3;
  }
  line(`Pagamentos do mês (${report.lines.length})`, { bold: true, size: 12 });
  for (const item of report.lines) {
    line(
      `${dateBR(item.paidOn)}  ${item.contractNumber ?? "-"}  ${KIND_LABELS[item.kind] ?? item.kind}`,
      { size: 9, right: centsToBRL(item.grossCents) },
    );
  }
  y += 3;
  line(
    "Impostos pela alíquota de referência; custo LSX por vidas x valor por vida. A nota fiscal e a fatura da LSX são a fonte final.",
    { size: 8 },
  );
  return pdf.output("blob");
}
