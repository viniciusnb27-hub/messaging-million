import { HandCoins } from "lucide-react";
import { GlassCard, MetricCard, StatusBadge } from "@/components/eva";
import {
  describeRevendaError,
  useRevendaSellerCommissionStatement,
} from "@/lib/eva/revenda-client";
import { formatMoneyCents } from "@/lib/eva/v11/format";
import {
  COMMISSION_STATUS_LABELS,
  INSTALLMENT_STATUS_LABELS,
  formatPeriodMonth,
} from "@/lib/eva/revenda-share-view";
import { useAuthStore } from "@/stores/authStore";

/**
 * What the franchise owes each of its sellers in the month. The franchise pays
 * them outside Eva; Eva only computes: one monthly value per paid sale, in three
 * monthly thirds (annual upfront: one), CLT only above the month goal.
 */
export function FranchiseSellerCommissionCard({
  empresaId,
  businessUnitId,
  periodMonth,
}: {
  empresaId?: string | null;
  businessUnitId?: string | null;
  periodMonth: string;
}) {
  const statement = useRevendaSellerCommissionStatement(empresaId, businessUnitId, periodMonth);
  // The leader is on the team but is paid by the 30% share, never as CLT/MEI.
  const viewerId = useAuthStore((state) => state.user?.id ?? null);

  if (statement.isLoading) {
    return (
      <GlassCard className="p-5">
        <p className="text-sm text-muted-foreground" role="status">
          Carregando a comissão dos vendedores…
        </p>
      </GlassCard>
    );
  }
  if (statement.isError || !statement.data) {
    return (
      <GlassCard className="space-y-3 p-5">
        <p className="text-sm text-muted-foreground" role="alert">
          {statement.error instanceof Error
            ? describeRevendaError(statement.error)
            : "Não foi possível carregar a comissão dos vendedores."}
        </p>
        <button
          type="button"
          className="rounded-lg border border-border px-3 py-2 text-sm font-medium hover:bg-muted"
          onClick={() => void statement.refetch()}
        >
          Tentar novamente
        </button>
      </GlassCard>
    );
  }

  const data = statement.data;
  return (
    <div className="space-y-4">
      <section className="grid gap-4 md:grid-cols-3" aria-label="Comissão dos vendedores no mês">
        <MetricCard
          label="A franquia deve aos vendedores"
          value={formatMoneyCents(data.totals.commissionDueCents)}
          helper={`Parcelas de ${formatPeriodMonth(data.periodMonth)}; o pagamento é feito fora da EVA`}
          icon={HandCoins}
          tone="info"
        />
        <MetricCard
          label="Parcelas canceladas"
          value={formatMoneyCents(data.totals.cancelledCents)}
          helper="Venda cancelada dentro dos 3 meses"
          icon={HandCoins}
          tone="warning"
        />
        <MetricCard
          label="A vencer nos próximos meses"
          value={formatMoneyCents(data.totals.upcomingCents)}
          helper="Parcelas futuras de vendas já pagas"
          icon={HandCoins}
          tone="neutral"
        />
      </section>
      <GlassCard className="overflow-hidden p-0">
        <div className="border-b border-border/70 px-5 py-4 sm:px-6">
          <h2 className="font-semibold">Quanto a franquia deve a cada vendedor</h2>
          <p className="mt-1 text-sm text-muted-foreground">
            Comissão = 1 mensalidade do plano vendido, paga em 3 parcelas mensais (plano anual à
            vista: 1 parcela). Só conta venda paga. MEI recebe em toda venda; CLT, só no que passar
            da meta do mês.
          </p>
        </div>
        {data.sellers.length ? (
          <div className="divide-y divide-border/60">
            {data.sellers.map((seller) => (
              <details key={seller.userId} className="group px-5 py-4 sm:px-6">
                <summary className="flex cursor-pointer list-none flex-wrap items-center justify-between gap-3">
                  <div className="min-w-0">
                    <p className="truncate font-medium">
                      {seller.name}
                      <span className="ml-2 text-xs font-normal text-muted-foreground">
                        {seller.userId === viewerId
                          ? "responsável pela franquia"
                          : (seller.contractType ?? "tipo não definido")}
                        {seller.active ? "" : " · inativo"}
                      </span>
                    </p>
                    <p className="mt-1 text-sm text-muted-foreground">
                      {seller.paidSalesInMonth} venda(s) paga(s) no mês ·{" "}
                      {formatMoneyCents(seller.productionCents)} vendido
                      {seller.contractType === "CLT" && seller.goalCents != null
                        ? ` · meta ${formatMoneyCents(seller.goalCents)} (${seller.goalProgressPercent ?? 0}%)`
                        : ""}
                    </p>
                    {seller.userId !== viewerId && COMMISSION_STATUS_LABELS[seller.status] ? (
                      <p className="mt-1 text-xs text-warning">
                        {COMMISSION_STATUS_LABELS[seller.status]}
                      </p>
                    ) : null}
                  </div>
                  <div className="text-right">
                    <p className="font-semibold">{formatMoneyCents(seller.commissionDueCents)}</p>
                    <p className="text-xs text-muted-foreground">
                      {seller.cancelledCents
                        ? `${formatMoneyCents(seller.cancelledCents)} cancelado · `
                        : ""}
                      {formatMoneyCents(seller.upcomingCents)} a vencer
                    </p>
                  </div>
                </summary>
                {seller.installments.length ? (
                  <ul className="mt-3 space-y-2 text-sm">
                    {seller.installments.map((installment) => (
                      <li
                        key={`${installment.contractId}:${installment.installmentNumber}`}
                        className="flex flex-wrap items-center justify-between gap-2 rounded-lg bg-muted/40 px-3 py-2"
                      >
                        <span>
                          {installment.contractNumber ?? "Contrato"} · parcela{" "}
                          {installment.installmentNumber}/{installment.installmentCount} ·{" "}
                          {formatPeriodMonth(installment.dueMonth)}
                        </span>
                        <span className="flex items-center gap-2">
                          {formatMoneyCents(installment.amountCents)}
                          <StatusBadge
                            tone={
                              installment.status === "due"
                                ? "success"
                                : installment.status === "cancelled"
                                  ? "warning"
                                  : "neutral"
                            }
                          >
                            {INSTALLMENT_STATUS_LABELS[installment.status] ?? installment.status}
                          </StatusBadge>
                        </span>
                      </li>
                    ))}
                  </ul>
                ) : (
                  <p className="mt-3 text-sm text-muted-foreground">
                    Nenhuma parcela neste mês nem a vencer.
                  </p>
                )}
              </details>
            ))}
          </div>
        ) : (
          <p className="px-5 py-7 text-sm text-muted-foreground">
            Ainda não há vendedores nesta franquia.
          </p>
        )}
      </GlassCard>
    </div>
  );
}
