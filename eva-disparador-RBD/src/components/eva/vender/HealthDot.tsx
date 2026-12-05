import { CLIENT_STATUS_LABEL, isClientStatus } from "@/components/eva/ds/client-status";
import { cn } from "@/lib/utils";

/**
 * Semáforo da carteira: 3 sinais simples que já existem hoje (pagamento pelo status do cliente,
 * última interação e próxima ação). O pior sinal manda: um vermelho deixa o ponto vermelho.
 */
export type HealthLevel = "green" | "yellow" | "red";

export type HealthSignal = { key: string; level: HealthLevel; text: string };

export type HealthInput = {
  /** Status único do cliente (`eva_client_status`). */
  status: string | null | undefined;
  /** `updated_at` do lead: última mexida conhecida. */
  lastInteractionAt: string | null | undefined;
  /** `next_action_at` do lead. */
  nextActionAt: string | null | undefined;
  now?: Date;
};

const DAY_MS = 86_400_000;
export const HEALTH_RANK: Record<HealthLevel, number> = { green: 0, yellow: 1, red: 2 };

function daysSince(iso: string | null | undefined, now: Date): number | null {
  if (!iso) return null;
  const time = new Date(iso).getTime();
  if (!Number.isFinite(time)) return null;
  return Math.max(0, Math.floor((now.getTime() - time) / DAY_MS));
}

export function computeHealth(input: HealthInput): { level: HealthLevel; signals: HealthSignal[] } {
  const now = input.now ?? new Date();
  const signals: HealthSignal[] = [];

  const status = isClientStatus(input.status) ? input.status : null;
  if (status === "INADIMPLENTE" || status === "SUSPENSO") {
    signals.push({ key: "pagamento", level: "red", text: "Pagamento em atraso" });
  } else if (status === "CANCELADO") {
    signals.push({ key: "pagamento", level: "red", text: "Plano cancelado" });
  } else if (status === "PAGANTE" || status === "DEPENDENTE" || status === "CORTESIA") {
    signals.push({ key: "pagamento", level: "green", text: "Pagamento em dia" });
  } else if (status) {
    signals.push({
      key: "pagamento",
      level: "yellow",
      text: `${CLIENT_STATUS_LABEL[status]}: ainda sem plano pago`,
    });
  }

  const idle = daysSince(input.lastInteractionAt, now);
  if (idle !== null) {
    if (idle > 30) {
      signals.push({ key: "interacao", level: "red", text: `Sem contato há ${idle} dias` });
    } else if (idle > 14) {
      signals.push({ key: "interacao", level: "yellow", text: `Sem contato há ${idle} dias` });
    } else {
      signals.push({ key: "interacao", level: "green", text: "Contato recente" });
    }
  }

  if (!input.nextActionAt) {
    signals.push({ key: "proxima", level: "yellow", text: "Sem próxima ação marcada" });
  } else {
    const due = new Date(input.nextActionAt).getTime();
    if (Number.isFinite(due) && due < now.getTime() - DAY_MS) {
      signals.push({ key: "proxima", level: "yellow", text: "Próxima ação atrasada" });
    } else {
      signals.push({ key: "proxima", level: "green", text: "Próxima ação marcada" });
    }
  }

  const level = signals.reduce<HealthLevel>(
    (worst, signal) => (HEALTH_RANK[signal.level] > HEALTH_RANK[worst] ? signal.level : worst),
    "green",
  );
  return { level, signals };
}

const LEVEL_CLASS: Record<HealthLevel, string> = {
  green: "bg-success",
  yellow: "bg-warning",
  red: "bg-destructive",
};
export const LEVEL_LABEL: Record<HealthLevel, string> = {
  green: "Tudo certo",
  yellow: "Atenção",
  red: "Precisa de você",
};

export function HealthDot({
  level,
  signals,
  className,
}: {
  level: HealthLevel;
  signals: readonly HealthSignal[];
  className?: string;
}) {
  const reasons = signals.filter((signal) => signal.level !== "green").map((s) => s.text);
  const title = reasons.length ? reasons.join(". ") : "Pagamento, contato e agenda em dia";
  return (
    <span
      role="img"
      aria-label={`${LEVEL_LABEL[level]}: ${title}`}
      title={title}
      data-health={level}
      className={cn("inline-block size-3 shrink-0 rounded-full", LEVEL_CLASS[level], className)}
    />
  );
}
