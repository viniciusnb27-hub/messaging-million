import type { RevendaShareStatement, RevendaTeamPerformance } from "@/lib/eva/revenda-client";

export const SHARE_LINE_STATUS_LABELS: Record<
  RevendaShareStatement["lines"][number]["status"],
  string
> = {
  frozen: "Calculado",
  preview: "Prévia",
  missing_lives: "Sem nº de vidas",
  missing_reference: "Sem referência",
};

export const LIVES_SOURCE_LABELS: Record<
  RevendaShareStatement["lines"][number]["coveredLivesSource"],
  string
> = {
  contract: "do contrato",
  offer: "do plano vendido",
  missing: "não informado",
};

/** "1550" basis points → "15,5%". */
export function formatRateBps(rateBps: number | null | undefined): string {
  if (rateBps == null) return "não definido";
  return `${(rateBps / 100).toLocaleString("pt-BR", { maximumFractionDigits: 2 })}%`;
}

/** First day of the month in São Paulo, as the RPCs expect (YYYY-MM-01). */
export function currentPeriodMonth(now = new Date()): string {
  const parts = new Intl.DateTimeFormat("en-CA", {
    timeZone: "America/Sao_Paulo",
    year: "numeric",
    month: "2-digit",
  }).formatToParts(now);
  const year = parts.find((part) => part.type === "year")?.value ?? String(now.getFullYear());
  const month = parts.find((part) => part.type === "month")?.value ?? "01";
  return `${year}-${month}-01`;
}

export function formatPeriodMonth(periodMonth: string): string {
  const [year, month] = periodMonth.split("-").map(Number);
  if (!year || !month) return periodMonth;
  return new Date(year, month - 1, 1).toLocaleDateString("pt-BR", {
    month: "long",
    year: "numeric",
  });
}

export function summarizeShareStatement(statement: RevendaShareStatement) {
  const { totals } = statement;
  return {
    receivedCents: totals.receivedCents,
    shareCents: totals.shareCents,
    previewShareCents: totals.previewShareCents,
    frozenShareCents: totals.frozenShareCents,
    payments: totals.payments,
    linesWithoutShare: totals.linesWithoutShare,
    /** Nothing is available to withdraw while the payout is paused. */
    availableCents: 0,
    formula:
      statement.references.taxRateBps == null || statement.references.lsxCostPerLifeCents == null
        ? "Aguardando a gestão aprovar o imposto e o custo LSX de referência para calcular os 30%."
        : `30% × (recebido − imposto de ${formatRateBps(statement.references.taxRateBps)} − R$ ${(
            statement.references.lsxCostPerLifeCents / 100
          ).toLocaleString("pt-BR", { minimumFractionDigits: 2 })} por vida (LSX))`,
  };
}

export function summarizeTeamPerformance(performance: RevendaTeamPerformance) {
  const active = performance.sellers.filter((seller) => seller.active);
  return {
    activeSellers: active.length,
    inactiveSellers: performance.sellers.length - active.length,
    openLeads: performance.sellers.reduce((sum, seller) => sum + seller.openLeads, 0),
    unassignedOpenLeads: performance.unassignedOpenLeads,
    paidContractsInMonth: performance.sellers.reduce(
      (sum, seller) => sum + seller.paidContractsInMonth,
      0,
    ),
    receivedInMonthCents: performance.sellers.reduce(
      (sum, seller) => sum + seller.receivedInMonthCents,
      0,
    ),
  };
}

export const CONTRACT_TYPE_LABELS: Record<"CLT" | "MEI", string> = {
  MEI: "MEI — comissão em toda venda paga",
  CLT: "CLT — comissão só acima da meta do mês",
};

export const COMMISSION_STATUS_LABELS: Record<string, string> = {
  ok: "",
  contract_type_missing: "Defina se é CLT ou MEI para calcular a comissão.",
  goal_missing: "CLT sem meta neste mês: defina a meta para calcular a comissão.",
};

export const INSTALLMENT_STATUS_LABELS: Record<string, string> = {
  due: "A pagar neste mês",
  scheduled: "A vencer",
  cancelled: "Cancelada",
  past: "Mês anterior",
};

/**
 * "5.000,00", "50,00" or "50" → cents; null when it is not a valid amount. A lone dot
 * followed by 1–2 digits ("5000.50") is a decimal point, never a thousands separator.
 */
export function parseMoneyToCents(value: string): number | null {
  const trimmed = value.trim().replace(/^R\$\s*/i, "");
  const normalized = /^\d+\.\d{1,2}$/.test(trimmed)
    ? trimmed
    : trimmed.replace(/\./g, "").replace(",", ".");
  if (!/^\d+(\.\d{1,2})?$/.test(normalized)) return null;
  return Math.round(Number(normalized) * 100);
}

/** Cents → the "5.000,00" text the goal box shows; parseMoneyToCents reads it back. */
export function formatCentsForInput(cents: number): string {
  return (cents / 100).toLocaleString("pt-BR", {
    minimumFractionDigits: 2,
    maximumFractionDigits: 2,
  });
}

const OPEN_LEAD_STATUSES = new Set(["active", "qualified"]);

/** Only open leads can move between sellers. */
export function isReassignableLeadStatus(status: string | null | undefined): boolean {
  return OPEN_LEAD_STATUSES.has(status ?? "");
}

export const LEAD_STATUS_LABELS: Record<string, string> = {
  active: "Em andamento",
  qualified: "Qualificado",
  converted: "Convertido",
  lost: "Perdido",
  archived: "Arquivado",
};
