import { CheckCircle2, ChevronRight } from "lucide-react";
import { Link } from "react-router-dom";
import { EmptyState, GlassCard, StatusBadge } from "@/components/eva";
import { Skeleton } from "@/components/ui/skeleton";
import { useFinanceReconciliationAlerts } from "@/hooks/useFinanceReconciliationAlerts";
import {
  severityLabel,
  type ReconciliationSeverity,
} from "@/lib/eva/finance/reconciliation-alerts";

const TONE: Record<ReconciliationSeverity, "danger" | "warning" | "neutral"> = {
  BLOCKING: "danger",
  ERROR: "danger",
  WARNING: "warning",
  INFO: "neutral",
};

function whenLabel(value: string | null) {
  if (!value) return null;
  const date = new Date(value);
  if (Number.isNaN(date.getTime())) return null;
  return date.toLocaleString("pt-BR", { dateStyle: "short", timeStyle: "short" });
}

/**
 * Lista de divergências da conciliação de hora em hora (Asaas × contratos × LSX). Fica na
 * tela Financeiro, aberta pelo alerta do dashboard ou pelo selo do menu. Só leitura: cada
 * item diz o que conferir; nada é corrigido nem enviado ao cliente por aqui.
 */
export function ReconciliationAlertsPanel() {
  const query = useFinanceReconciliationAlerts();
  const data = query.data;
  const lastRun = whenLabel(data?.lastRunAt ?? null);

  return (
    <div data-testid="conciliacao-divergencias">
      <GlassCard className="overflow-hidden p-0">
        <div className="flex flex-wrap items-center justify-between gap-2 border-b border-border/70 px-4 py-3.5 sm:px-5">
          <div className="min-w-0">
            <h2 className="text-base font-semibold">Divergências da conciliação</h2>
            <p className="text-xs text-muted-foreground">
              {lastRun ? `Conferido em ${lastRun}, a cada hora.` : "Conferida a cada hora."}
            </p>
          </div>
          {data ? (
            <StatusBadge tone={data.open ? "warning" : "success"}>
              {data.open
                ? `${data.open} ${data.open === 1 ? "alerta aberto" : "alertas abertos"}`
                : "Tudo conciliado"}
            </StatusBadge>
          ) : null}
        </div>

        {query.isLoading ? (
          <div className="space-y-3 p-5">
            <Skeleton className="h-5 w-3/4" />
            <Skeleton className="h-5 w-2/3" />
          </div>
        ) : query.isError ? (
          <div className="p-5 text-sm text-muted-foreground" role="status">
            Não foi possível carregar as divergências agora. Tente de novo em instantes.
          </div>
        ) : data && data.alerts.length ? (
          <ul className="divide-y divide-border/60">
            {data.alerts.map((alert) => {
              const changed = whenLabel(alert.changedAt);
              return (
                <li key={alert.id} className="flex items-start gap-3 px-4 py-3.5 sm:px-5">
                  <span
                    className={
                      TONE[alert.severity] === "danger"
                        ? "mt-1.5 size-2.5 shrink-0 rounded-full bg-destructive"
                        : "mt-1.5 size-2.5 shrink-0 rounded-full bg-warning"
                    }
                    aria-hidden="true"
                  />
                  <div className="min-w-0 flex-1">
                    <p className="font-medium leading-5 text-foreground">{alert.label}</p>
                    {alert.action ? (
                      <p className="mt-0.5 text-sm leading-5 text-muted-foreground">
                        {alert.action}
                      </p>
                    ) : null}
                    <p className="mt-1 text-xs text-muted-foreground">
                      {alert.count} {alert.count === 1 ? "caso" : "casos"}
                      {changed ? ` · atualizado em ${changed}` : ""}
                    </p>
                  </div>
                  <StatusBadge tone={TONE[alert.severity]}>
                    {severityLabel(alert.severity)}
                  </StatusBadge>
                </li>
              );
            })}
          </ul>
        ) : data && !data.enabled ? (
          <div className="p-6">
            <EmptyState
              icon={CheckCircle2}
              title="Conferência ainda desligada"
              description="Quando a Diretoria ligar a conciliação, as divergências aparecem aqui."
            />
          </div>
        ) : (
          <div className="p-6">
            <EmptyState
              icon={CheckCircle2}
              title="Nenhuma divergência agora"
              description="Pagamentos, contratos e acessos da LSX estão batendo."
              action={
                <Link
                  to="/financeiro/operacao/receber"
                  className="inline-flex items-center gap-0.5 text-sm font-medium text-primary"
                >
                  Ver contas a receber
                  <ChevronRight className="size-4" aria-hidden="true" />
                </Link>
              }
            />
          </div>
        )}
      </GlassCard>
    </div>
  );
}
