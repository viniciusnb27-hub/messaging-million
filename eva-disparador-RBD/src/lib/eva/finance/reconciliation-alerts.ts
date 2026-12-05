import { createRpcCaller } from "@/lib/eva/rpc";

/**
 * Alertas abertos da conciliação de hora em hora (Asaas × contratos × LSX).
 * Só ids e contagens: nenhum nome, CPF ou telefone. Leitura apenas.
 */
export type ReconciliationSeverity = "BLOCKING" | "ERROR" | "WARNING" | "INFO";

export type ReconciliationAlert = {
  id: string;
  code: string;
  severity: ReconciliationSeverity;
  label: string;
  action: string;
  count: number;
  reportDate: string | null;
  detectedAt: string | null;
  changedAt: string | null;
};

export type ReconciliationAlerts = {
  enabled: boolean;
  lastRunAt: string | null;
  open: number;
  blocking: number;
  alerts: ReconciliationAlert[];
};

/** Rota do 1 clique: a lista de divergências dentro do Financeiro (sem rota nova). */
export const RECONCILIATION_LIST_HREF = "/financeiro?divergencias=1";

const rec = (value: unknown): Record<string, unknown> =>
  value && typeof value === "object" && !Array.isArray(value)
    ? (value as Record<string, unknown>)
    : {};
const num = (value: unknown): number => {
  const parsed = Number(value);
  return Number.isFinite(parsed) ? parsed : 0;
};
const str = (value: unknown): string | null => (typeof value === "string" && value ? value : null);

const SEVERITIES: ReconciliationSeverity[] = ["BLOCKING", "ERROR", "WARNING", "INFO"];

export function parseReconciliationAlerts(raw: unknown): ReconciliationAlerts {
  const root = rec(raw);
  const list = Array.isArray(root.alerts) ? root.alerts : [];
  const alerts = list.map((item) => {
    const a = rec(item);
    const severity = SEVERITIES.includes(a.severity as ReconciliationSeverity)
      ? (a.severity as ReconciliationSeverity)
      : "WARNING";
    return {
      id: str(a.id) ?? "",
      code: str(a.code) ?? "",
      severity,
      label: str(a.label) ?? "Divergência na conciliação",
      action: str(a.action) ?? "",
      count: num(a.count),
      reportDate: str(a.reportDate),
      detectedAt: str(a.detectedAt),
      changedAt: str(a.changedAt),
    };
  });
  return {
    enabled: root.enabled === true,
    lastRunAt: str(root.lastRunAt),
    open: num(root.open),
    blocking: num(root.blocking),
    alerts,
  };
}

const rpc = createRpcCaller("eva_finance_reconciliation_alerts_failed");

export async function fetchReconciliationAlerts(empresaId: string): Promise<ReconciliationAlerts> {
  const raw = await rpc("eva_finance_reconciliation_alerts", { p_empresa_id: empresaId });
  return parseReconciliationAlerts(raw);
}

/** Rótulo em PT-BR da gravidade (sem jargão). */
export function severityLabel(severity: ReconciliationSeverity): string {
  switch (severity) {
    case "BLOCKING":
      return "Urgente";
    case "ERROR":
      return "Importante";
    case "WARNING":
      return "Conferir";
    default:
      return "Aviso";
  }
}

/** Texto do selo do menu: some quando não há nada; limita a 99+. */
export function badgeText(open: number): string | null {
  if (!Number.isFinite(open) || open <= 0) return null;
  return open > 99 ? "99+" : String(Math.floor(open));
}
