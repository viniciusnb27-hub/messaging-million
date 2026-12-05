import { evaRpc } from "@/integrations/supabase/rpc";

export type CockpitCampaign = {
  id: string;
  name: string;
  status: string;
  total_contacts: number;
  sent_count: number;
  replied_count: number;
};

export type CockpitApproval = {
  campaign_id: string;
  campaign_kind: string;
  requested_at: string;
  name: string | null;
};

/** Filtros padrão da Diretoria no Cockpit: período, produto, canal e dono (todos opcionais). */
export type CockpitFilters = {
  /** Datas "AAAA-MM-DD" (São Paulo). Sem elas, os últimos 7 dias. */
  periodStart?: string | null;
  periodEnd?: string | null;
  productId?: string | null;
  channel?: string | null;
  ownerKind?: string | null;
};

export type CockpitSnapshot = {
  generatedAt: string | null;
  sales: { todayCents: number; weekCents: number; monthCents: number; periodCents: number };
  salesCount: { today: number; week: number; month: number; period: number };
  funnel: {
    days: number;
    sent: number;
    replied: number;
    signups: number;
    pixGenerated: number;
    pixPaid: number;
  };
  recurring: { monthCents: number; activeContracts: number };
  delinquency: {
    overdueCount: number;
    overdueCents: number;
    billedMonthCents: number;
    /** Tudo o que já venceu até hoje (sem cancelado): a base da taxa de inadimplência. */
    billedToDateCents: number;
  };
  chips: { healthy: number; down: number; total: number };
  campaigns: CockpitCampaign[];
  pendingApprovals: { campaigns: number; items: CockpitApproval[] };
  aiCostCents: number | null;
};

const num = (value: unknown) => {
  const parsed = Number(value);
  return Number.isFinite(parsed) ? parsed : 0;
};

const rec = (value: unknown): Record<string, unknown> =>
  value && typeof value === "object" && !Array.isArray(value)
    ? (value as Record<string, unknown>)
    : {};

const list = (value: unknown): Record<string, unknown>[] =>
  Array.isArray(value) ? value.map(rec) : [];

/** Percent 0-100 of part/total; null when there is no base to divide by. */
export function ratePercent(part: number, total: number): number | null {
  return total > 0 ? (part / total) * 100 : null;
}

export function parseCockpitSnapshot(raw: unknown): CockpitSnapshot {
  const root = rec(raw);
  const sales = rec(root.sales);
  const funnel = rec(root.funnel);
  const recurring = rec(root.recurring);
  const delinquency = rec(root.delinquency);
  const chips = rec(root.chips);
  const approvals = rec(root.pending_approvals);
  const aiCost = rec(root.ai_cost);
  return {
    generatedAt: typeof root.generated_at === "string" ? root.generated_at : null,
    sales: {
      todayCents: num(sales.today_cents),
      weekCents: num(sales.week_cents),
      monthCents: num(sales.month_cents),
      periodCents: num(sales.period_cents),
    },
    salesCount: {
      today: num(sales.today_count),
      week: num(sales.week_count),
      month: num(sales.month_count),
      period: num(sales.period_count),
    },
    funnel: {
      days: num(funnel.days) || 7,
      sent: num(funnel.sent),
      replied: num(funnel.replied),
      signups: num(funnel.signups),
      pixGenerated: num(funnel.pix_generated),
      pixPaid: num(funnel.pix_paid),
    },
    recurring: {
      monthCents: num(recurring.month_cents),
      activeContracts: num(recurring.active_contracts),
    },
    delinquency: {
      overdueCount: num(delinquency.overdue_count),
      overdueCents: num(delinquency.overdue_cents),
      billedMonthCents: num(delinquency.billed_month_cents),
      billedToDateCents: num(delinquency.billed_to_date_cents),
    },
    chips: {
      healthy: num(chips.healthy),
      down: num(chips.down),
      total: num(chips.total),
    },
    campaigns: list(root.campaigns).map((row) => ({
      id: String(row.id ?? ""),
      name: String(row.name ?? "Campanha"),
      status: String(row.status ?? ""),
      total_contacts: num(row.total_contacts),
      sent_count: num(row.sent_count),
      replied_count: num(row.replied_count),
    })),
    pendingApprovals: {
      campaigns: num(approvals.campaigns),
      items: list(approvals.items).map((row) => ({
        campaign_id: String(row.campaign_id ?? ""),
        campaign_kind: String(row.campaign_kind ?? "whatsapp"),
        requested_at: String(row.requested_at ?? ""),
        name: typeof row.name === "string" ? row.name : null,
      })),
    },
    aiCostCents: root.ai_cost == null ? null : num(aiCost.total_cents),
  };
}

export async function fetchCockpitSnapshot(
  empresaId: string,
  filters: CockpitFilters = {},
): Promise<CockpitSnapshot> {
  const { data, error } = await evaRpc("eva_cockpit_snapshot", {
    p_empresa_id: empresaId,
    p_period_start: filters.periodStart ?? null,
    p_period_end: filters.periodEnd ?? null,
    p_product_id: filters.productId ?? null,
    p_channel: filters.channel ?? null,
    p_owner_kind: filters.ownerKind ?? null,
  });
  if (error) throw new Error(error.message);
  return parseCockpitSnapshot(data);
}
