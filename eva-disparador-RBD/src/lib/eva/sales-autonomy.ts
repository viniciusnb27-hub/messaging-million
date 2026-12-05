import { evaRpc } from "@/integrations/supabase/rpc";

export type SalesAutonomyReason = { reason: string; count: number };

export type SalesAutonomyReport = {
  start: string;
  end: string;
  paidSales: number;
  alone: number;
  handed: number;
  /** 0 a 1; null quando não houve venda no período. */
  autonomyRate: number | null;
  revenueAloneCents: number;
  revenueHandedCents: number;
  handoffsTotal: number;
  reasons: SalesAutonomyReason[];
};

const REASON_LABELS: Record<string, string> = {
  empresa_5_ou_mais_vidas: "Empresa com 5 ou mais vidas",
  familia_acima_do_portal: "Família acima do limite do portal",
  modelo: "A Eva pediu ajuda",
};

export function salesHandoffReasonLabel(reason: string): string {
  return REASON_LABELS[reason] ?? "Outro motivo";
}

function int(value: unknown): number {
  const n = typeof value === "number" ? value : typeof value === "string" ? Number(value) : NaN;
  return Number.isFinite(n) && n > 0 ? Math.round(n) : 0;
}

function text(value: unknown): string {
  return typeof value === "string" ? value : "";
}

export function parseSalesAutonomyReport(raw: unknown): SalesAutonomyReport {
  const o = raw && typeof raw === "object" ? (raw as Record<string, unknown>) : {};
  const period =
    o.period && typeof o.period === "object" ? (o.period as Record<string, unknown>) : {};
  const rate = typeof o.autonomy_rate === "number" ? o.autonomy_rate : Number(o.autonomy_rate);
  const reasons = (Array.isArray(o.handoff_reasons) ? o.handoff_reasons : [])
    .map((r) => {
      const row = r && typeof r === "object" ? (r as Record<string, unknown>) : {};
      return { reason: text(row.reason), count: int(row.count) };
    })
    .filter((r) => r.reason && r.count > 0);
  return {
    start: text(period.start),
    end: text(period.end),
    paidSales: int(o.paid_sales),
    alone: int(o.alone),
    handed: int(o.handed),
    autonomyRate:
      o.autonomy_rate === null || o.autonomy_rate === undefined || !Number.isFinite(rate)
        ? null
        : Math.min(Math.max(rate, 0), 1),
    revenueAloneCents: int(o.revenue_alone_cents),
    revenueHandedCents: int(o.revenue_handed_cents),
    handoffsTotal: int(o.handoffs_total),
    reasons,
  };
}

/** "75%" para 0,75; "—" quando não há venda para medir. */
export function formatAutonomyRate(rate: number | null): string {
  return rate === null ? "—" : `${Math.round(rate * 100).toLocaleString("pt-BR")}%`;
}

export async function fetchSalesAutonomyReport(
  empresaId: string,
  from: string,
  to: string,
): Promise<SalesAutonomyReport> {
  const { data, error } = await evaRpc("eva_sales_autonomy_report", {
    p_empresa_id: empresaId,
    p_from: from,
    p_to: to,
  });
  if (error) throw new Error(error.message);
  return parseSalesAutonomyReport(data);
}
