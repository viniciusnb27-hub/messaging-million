import type { Tone } from "./StoreFormat";

/** Limiares da saúde: verde abaixo do aviso, amarelo no aviso, vermelho no crítico. */
export const HEALTH_THRESHOLDS = {
  /** Faturáveis pendentes: aviso a partir de 1, crítico a partir de 50. */
  pendingWarn: 1,
  pendingCritical: 50,
  /** Falhas: qualquer falha já é crítica. */
  failedCritical: 1,
  /** Idade do pendente mais antigo, em minutos: aviso 30 min, crítico 6 h. */
  oldestWarnMinutes: 30,
  oldestCriticalMinutes: 360,
  /** Provisionamento pendente: aviso a partir de 1, crítico a partir de 10. */
  provisionPendingWarn: 1,
  provisionPendingCritical: 10,
  /** Cancelados em 24h: aviso a partir de 20% dos criados (mínimo de 10 criados). */
  cancelWarnPct: 20,
  cancelMinOrders: 10,
} as const;

export type Level = { tone: Tone; label: string };

const GREEN: Level = { tone: "success", label: "Em dia" };
const YELLOW: Level = { tone: "warning", label: "Atenção" };
const RED: Level = { tone: "danger", label: "Crítico" };

export function queueLevel(
  pending: number,
  failed: number,
  oldestAt: string | null,
  now = Date.now(),
): Level {
  const t = HEALTH_THRESHOLDS;
  const oldest = oldestAt ? new Date(oldestAt).getTime() : NaN;
  const minutes = Number.isNaN(oldest) ? 0 : (now - oldest) / 60_000;
  if (
    failed >= t.failedCritical ||
    pending >= t.pendingCritical ||
    minutes >= t.oldestCriticalMinutes
  )
    return RED;
  if (pending >= t.pendingWarn && minutes >= t.oldestWarnMinutes) return YELLOW;
  return GREEN;
}

export function provisioningLevel(failed24h: number, pending: number): Level {
  const t = HEALTH_THRESHOLDS;
  if (failed24h >= t.failedCritical || pending >= t.provisionPendingCritical) return RED;
  if (pending >= t.provisionPendingWarn) return YELLOW;
  return GREEN;
}

export function ordersLevel(created: number, cancelled: number): Level {
  const t = HEALTH_THRESHOLDS;
  if (created >= t.cancelMinOrders && (cancelled / created) * 100 >= t.cancelWarnPct) return YELLOW;
  return GREEN;
}
