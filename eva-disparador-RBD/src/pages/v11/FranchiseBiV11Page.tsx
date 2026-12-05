import { CalendarClock, HandCoins, Landmark, Target, UsersRound } from "lucide-react";
import { GlassCard, MetricCard, PageHeader, StatusBadge } from "@/components/eva";
import { FranchiseShareBasisPendingNotice } from "@/components/eva/FranchiseShareBasisPendingNotice";
import {
  V11ReadModelEmpty,
  V11ReadModelError,
  V11ReadModelLoading,
} from "@/components/eva/V11ReadModelState";
import { useEvaV11Runtime } from "@/hooks/useEvaV11Runtime";
import { useEvaV11ReadModel } from "@/lib/eva/v11/api";
import { currentMonthRange, formatMoneyCents, formatPeriodBR } from "@/lib/eva/v11/format";
import { isFranchiseBiSummary } from "@/lib/eva/v11/franchise-read-models";

const CONTRACT_STATUS_LABELS: Record<string, string> = {
  active: "Ativo",
  pending: "Pendente",
  cancelled: "Cancelado",
  canceled: "Cancelado",
  suspended: "Suspenso",
  expired: "Vencido",
};

export default function FranchiseBiV11Page() {
  const runtime = useEvaV11Runtime();
  const empresaId = runtime.data?.empresaId ?? null;
  const unitId = runtime.data?.primaryBusinessUnitId ?? null;
  const period = currentMonthRange();
  const bi = useEvaV11ReadModel<unknown>({
    name: "eva_franchise_bi_summary",
    args: {
      p_empresa_id: empresaId,
      p_business_unit_id: unitId,
      p_period_start: period.start,
      p_period_end: period.end,
    },
    enabled: Boolean(empresaId && unitId),
    refetchInterval: 30_000,
  });

  if (runtime.isLoading || bi.isLoading) return <V11ReadModelLoading />;
  // A failed account lookup is not the same as "no franchise linked".
  if (runtime.isError) {
    return (
      <V11ReadModelError
        message={runtime.error instanceof Error ? runtime.error.message : undefined}
        onRetry={() => void runtime.refetch()}
      />
    );
  }
  if (!unitId) {
    return (
      <div className="space-y-6 pb-8">
        <PageHeader
          eyebrow="Franquia"
          title="BI da unidade"
          description="Resultado gerencial, carteira, previsão de caixa e orçamento somente desta franquia."
        />
        <V11ReadModelEmpty description="Nenhuma franquia está vinculada a este usuário. A EVA não tenta inferir uma franquia sem vínculo explícito." />
      </div>
    );
  }
  if (bi.isError) {
    return (
      <V11ReadModelError
        message={bi.error instanceof Error ? bi.error.message : undefined}
        onRetry={() => void bi.refetch()}
      />
    );
  }
  if (!isFranchiseBiSummary(bi.data)) {
    return <V11ReadModelEmpty description="O BI da franquia ainda não tem dados neste período." />;
  }

  const data = bi.data;
  const activeContracts = data.customers.customers.filter(
    (customer) => customer.contractStatus === "active",
  ).length;
  return (
    <div className="space-y-6 pb-8">
      <PageHeader
        eyebrow="Franquia"
        title="BI da unidade"
        description="Resultado gerencial, carteira, previsão de caixa e orçamento somente desta franquia."
        meta={[{ label: "Período", value: formatPeriodBR(period.start, period.end) }]}
        actions={<StatusBadge tone="info">Dados reais</StatusBadge>}
      />
      {data.finance.franchiseShareBasisStatus !== "verified" ? (
        <FranchiseShareBasisPendingNotice />
      ) : null}
      <section className="grid gap-4 md:grid-cols-2 xl:grid-cols-4">
        <MetricCard
          label="Receita bruta"
          value={formatMoneyCents(data.finance.dre.grossRevenueCents)}
          helper={`Resultado gerencial ${formatMoneyCents(data.finance.dre.managementResultCents)}`}
          icon={Landmark}
          tone="info"
        />
        <MetricCard
          label="Clientes"
          value={data.customers.customers.length}
          helper={`${activeContracts} contrato(s) ativo(s)`}
          icon={UsersRound}
          tone="neutral"
        />
        <MetricCard
          label="Caixa previsto (30 dias)"
          value={formatMoneyCents(data.forecast30d.netForecastCents)}
          helper={`Entradas ${formatMoneyCents(data.forecast30d.expectedInflowCents)}`}
          icon={CalendarClock}
          tone={data.forecast30d.netForecastCents >= 0 ? "success" : "warning"}
        />
        <MetricCard
          label="Orçamento x realizado"
          value={formatMoneyCents(data.budget.actualCents)}
          helper={`Orçado ${formatMoneyCents(data.budget.budgetCents)} · ${data.budget.variancePercent}%`}
          icon={Target}
          tone="neutral"
        />
      </section>
      <GlassCard className="overflow-hidden p-0">
        <div className="border-b border-border/70 px-5 py-4 sm:px-6">
          <h2 className="font-semibold">Contratos da carteira</h2>
        </div>
        {data.customers.customers.length ? (
          <div className="divide-y divide-border/60">
            {data.customers.customers.map((customer) => (
              <div
                key={`${customer.customerId}:${customer.contractId ?? ""}`}
                className="flex flex-wrap items-center justify-between gap-3 px-5 py-4"
              >
                <div className="min-w-0">
                  <p className="truncate font-medium">
                    {customer.contractNumber ?? "Contrato sem número"}
                  </p>
                  <p className="mt-1 text-sm text-muted-foreground">
                    Recebido: {formatMoneyCents(customer.receivedNetCents ?? 0)}
                  </p>
                </div>
                <div className="flex items-center gap-3">
                  <HandCoins className="size-4 text-muted-foreground" aria-hidden="true" />
                  <span className="font-semibold">
                    {formatMoneyCents(customer.grossAmountCents ?? 0)}
                  </span>
                  <StatusBadge tone={customer.contractStatus === "active" ? "success" : "neutral"}>
                    {(customer.contractStatus && CONTRACT_STATUS_LABELS[customer.contractStatus]) ??
                      customer.contractStatus ??
                      "sem status"}
                  </StatusBadge>
                </div>
              </div>
            ))}
          </div>
        ) : (
          <p className="px-5 py-7 text-sm text-muted-foreground">
            Ainda não há contratos na carteira desta franquia.
          </p>
        )}
      </GlassCard>
    </div>
  );
}
