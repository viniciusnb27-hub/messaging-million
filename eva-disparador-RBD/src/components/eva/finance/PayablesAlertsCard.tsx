import { useQuery } from "@tanstack/react-query";
import { Link } from "react-router-dom";
import { GlassCard, StatusBadge } from "@/components/eva/primitives";
import { Button } from "@/components/ui/button";
import { createRpcCaller } from "@/lib/eva/rpc";
import { formatDateBR, formatMoneyCents } from "@/lib/eva/v11/format";
import {
  dueLabel,
  readPayablesAlerts,
  type PayableAlertItem,
} from "@/lib/eva/finance/payables-alerts";

const rpc = createRpcCaller("eva_finance_payables_alerts_failed");

/**
 * "Contas a pagar: vencidas e vencendo" (flag eva.finance_payables_alerts). Com a flag desligada,
 * ou sem nada vencido nem vencendo em 3 dias, não aparece nada. Só leitura; a baixa é na lista.
 */
export function PayablesAlertsCard({ empresaId }: { empresaId: string }) {
  const query = useQuery({
    queryKey: ["eva-finance-payables-alerts", empresaId],
    retry: false,
    refetchInterval: 60_000,
    queryFn: async () =>
      readPayablesAlerts(await rpc("eva_finance_payables_alerts", { p_empresa_id: empresaId })),
  });
  const data = query.data;
  if (!data?.enabled) return null;
  const items = [...data.overdue.items, ...data.dueSoon.items];
  if (items.length === 0) return null;

  return (
    <GlassCard className="p-5 sm:p-6" data-testid="payables-alerts-card">
      <div className="flex flex-wrap items-start justify-between gap-4">
        <div>
          <h2 className="text-base font-semibold">Contas a pagar: vencidas e vencendo</h2>
          <p className="mt-1 text-sm text-muted-foreground">
            {data.overdue.count} vencida(s) ({formatMoneyCents(data.overdue.totalCents)}) e{" "}
            {data.dueSoon.count} vencendo em até 3 dias ({formatMoneyCents(data.dueSoon.totalCents)}
            ). Próximos 30 dias: {data.upcoming.count + data.dueSoon.count} conta(s).
          </p>
        </div>
        <StatusBadge tone={data.overdue.count > 0 ? "danger" : "warning"}>
          {data.overdue.count > 0 ? "Atrasada" : "Vence em breve"}
        </StatusBadge>
      </div>
      <ul className="mt-4 divide-y divide-border/70">
        {items.map((item) => (
          <AlertRow key={`${item.source}:${item.id}`} item={item} />
        ))}
      </ul>
      <Button asChild variant="ghost" className="mt-3 -ml-3 w-fit px-3 text-primary">
        <Link to="/financeiro/operacao/pagar">Abrir contas a pagar</Link>
      </Button>
    </GlassCard>
  );
}

function AlertRow({ item }: { item: PayableAlertItem }) {
  return (
    <li className="flex items-center justify-between gap-4 py-3">
      <div className="min-w-0">
        <p className="truncate text-sm font-medium text-foreground">{item.supplier}</p>
        <p className="truncate text-xs text-muted-foreground">
          {item.description ? `${item.description} · ` : ""}
          {formatDateBR(item.dueDate)} · {dueLabel(item.daysToDue)}
        </p>
      </div>
      <span
        className={`shrink-0 text-sm font-semibold ${item.daysToDue < 0 ? "text-destructive" : ""}`}
      >
        {formatMoneyCents(item.amountCents)}
      </span>
    </li>
  );
}
