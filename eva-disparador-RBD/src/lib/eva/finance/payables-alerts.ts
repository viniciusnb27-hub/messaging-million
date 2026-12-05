/**
 * Contas a pagar vencidas e vencendo (20261110390000, flag eva.finance_payables_alerts).
 * A regra (quem vê, o que entra em cada grupo) fica no banco; aqui só a leitura defensiva.
 */
export type PayableAlertItem = {
  source: "payable" | "debt";
  id: string;
  supplier: string;
  description: string;
  amountCents: number;
  dueDate: string;
  daysToDue: number;
};

export type PayableAlertBucket = { count: number; totalCents: number; items: PayableAlertItem[] };

export type PayablesAlerts = {
  enabled: boolean;
  overdue: PayableAlertBucket;
  dueSoon: PayableAlertBucket;
  upcoming: PayableAlertBucket;
};

const EMPTY: PayableAlertBucket = { count: 0, totalCents: 0, items: [] };

function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === "object" && value !== null && !Array.isArray(value);
}

function readInt(value: unknown): number | null {
  return typeof value === "number" && Number.isFinite(value) ? Math.trunc(value) : null;
}

function readItem(value: unknown): PayableAlertItem | null {
  if (!isRecord(value)) return null;
  const amountCents = readInt(value.amountCents);
  const daysToDue = readInt(value.daysToDue);
  if (
    (value.source !== "payable" && value.source !== "debt") ||
    typeof value.id !== "string" ||
    typeof value.dueDate !== "string" ||
    amountCents === null ||
    amountCents < 0 ||
    daysToDue === null
  ) {
    return null;
  }
  return {
    source: value.source,
    id: value.id,
    supplier: typeof value.supplier === "string" ? value.supplier : "Sem fornecedor",
    description: typeof value.description === "string" ? value.description : "",
    amountCents,
    dueDate: value.dueDate,
    daysToDue,
  };
}

function readBucket(value: unknown): PayableAlertBucket {
  if (!isRecord(value)) return EMPTY;
  const items = Array.isArray(value.items)
    ? value.items.map(readItem).filter((item): item is PayableAlertItem => item !== null)
    : [];
  return {
    count: Math.max(readInt(value.count) ?? 0, 0),
    totalCents: Math.max(readInt(value.totalCents) ?? 0, 0),
    items,
  };
}

/** Lê a resposta de eva_finance_payables_alerts; resposta estranha vira quadro desligado. */
export function readPayablesAlerts(value: unknown): PayablesAlerts {
  if (!isRecord(value) || value.enabled !== true) {
    return { enabled: false, overdue: EMPTY, dueSoon: EMPTY, upcoming: EMPTY };
  }
  return {
    enabled: true,
    overdue: readBucket(value.overdue),
    dueSoon: readBucket(value.dueSoon),
    upcoming: readBucket(value.upcoming),
  };
}

/** Texto curto do prazo: "venceu há 2 dias", "vence hoje", "vence em 3 dias". */
export function dueLabel(daysToDue: number): string {
  if (daysToDue < 0) {
    const days = Math.abs(daysToDue);
    return `venceu há ${days} ${days === 1 ? "dia" : "dias"}`;
  }
  if (daysToDue === 0) return "vence hoje";
  return `vence em ${daysToDue} ${daysToDue === 1 ? "dia" : "dias"}`;
}
