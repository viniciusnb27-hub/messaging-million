import { useFinanceReconciliationAlerts } from "@/hooks/useFinanceReconciliationAlerts";
import { badgeText } from "@/lib/eva/finance/reconciliation-alerts";
import { cn } from "@/lib/utils";

/**
 * Selo do item "Financeiro" no menu: quantas divergências da conciliação estão abertas.
 * Some quando não há nenhuma (ou quando o usuário não lê o financeiro).
 */
/** O item Financeiro do menu (o do dono aponta para a gestão financeira) leva o selo. */
export const isFinanceNavItem = (item: { title: string; href: string }) =>
  item.title === "Financeiro" && item.href.startsWith("/financeiro");

export function FinanceReconciliationNavBadge({
  item,
  className,
}: {
  item: { title: string; href: string };
  className?: string;
}) {
  const { data } = useFinanceReconciliationAlerts();
  const text = badgeText(data?.open ?? 0);
  if (!text || !isFinanceNavItem(item)) return null;
  return (
    <span
      data-testid="selo-financeiro-divergencias"
      role="status"
      aria-label={`${data?.open} divergências da conciliação abertas`}
      className={cn(
        "inline-flex min-w-5 items-center justify-center rounded-full bg-destructive px-1.5 text-[0.65rem] font-semibold leading-5 text-destructive-foreground",
        className,
      )}
    >
      {text}
    </span>
  );
}
