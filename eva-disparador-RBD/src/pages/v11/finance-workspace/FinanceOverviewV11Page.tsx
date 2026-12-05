import {
  ArrowDownRight,
  ArrowUpRight,
  Building2,
  CalendarClock,
  ChartNoAxesCombined,
  CircleDollarSign,
  Landmark,
  ReceiptText,
  RefreshCw,
  WalletCards,
} from "lucide-react";
import { Link } from "react-router-dom";
import { Button } from "@/components/ui/button";
import { GlassCard, MetricCard, PageHeader, StatusBadge } from "@/components/eva";
import { V11ReadModelError, V11ReadModelLoading } from "@/components/eva/V11ReadModelState";
import { FranchiseShareBasisPendingNotice } from "@/components/eva/FranchiseShareBasisPendingNotice";
import { ContractFinesManualCollectionNotice } from "@/components/eva/ContractFinesManualCollectionNotice";
import { MonthCloseCard } from "@/components/eva/finance/MonthCloseCard";
import { CashReceiptsCard } from "@/components/eva/finance/CashReceiptsCard";
import { PayablesAlertsCard } from "@/components/eva/finance/PayablesAlertsCard";
import { RefundsCard } from "@/components/eva/finance/RefundsCard";
import { CnpjMoneyCard } from "@/components/eva/finance/CnpjMoneyCard";
import { PayoutApprovalsCard } from "@/components/eva/bank/PayoutApprovalsCard";
import { SaleSplitCard } from "@/components/eva/bank/SaleSplitCard";
import { FLAG_BANK_PAYOUTS } from "@/lib/eva/bank";
import { hasEvaV11Flag } from "@/lib/eva/v11/runtime";
import { useEvaV11Runtime } from "@/hooks/useEvaV11Runtime";
import { useEvaV11ReadModel } from "@/lib/eva/v11/api";
import { currentMonthRange, formatMoneyCents, formatPeriodBR } from "@/lib/eva/v11/format";

type FinanceCommandCenter = {
  dre?: {
    grossRevenueCents?: number;
    netRevenueCents?: number;
    contributionMarginCents?: number;
    managementResultCents?: number;
  };
  payablesPendingCents?: number;
  payablesOverdueCents?: number;
  receivablesAvailableCents?: number;
  receivablesOverdueCents?: number;
  debtBalanceCents?: number;
  units?: Array<{ id?: string; name?: string }>;
};

function money(value: number | undefined) {
  return formatMoneyCents(value ?? 0);
}

export default function FinanceOverviewV11Page() {
  const runtime = useEvaV11Runtime();
  const period = currentMonthRange();
  const context = runtime.data;
  const center = useEvaV11ReadModel<FinanceCommandCenter>({
    name: "eva_finance_command_center",
    args: context
      ? {
          p_empresa_id: context.empresaId,
          p_period_start: period.start,
          p_period_end: period.end,
        }
      : {},
    enabled: Boolean(context),
    refetchInterval: 20_000,
  });

  if (runtime.isLoading || center.isLoading) return <V11ReadModelLoading />;
  if (center.isError) {
    return (
      <V11ReadModelError
        message={center.error instanceof Error ? center.error.message : undefined}
        onRetry={() => void center.refetch()}
      />
    );
  }

  const data = center.data;
  if (!data) return null;

  const netRevenue = data.dre?.netRevenueCents ?? 0;
  const marginCents = data.dre?.contributionMarginCents ?? 0;
  const result = data.dre?.managementResultCents ?? 0;
  const margin = netRevenue > 0 ? Math.round((marginCents * 100) / netRevenue) : 0;
  const priorities = [
    {
      title: "Contas a receber",
      value: money(data.receivablesAvailableCents),
      helper:
        (data.receivablesOverdueCents ?? 0) > 0
          ? `${money(data.receivablesOverdueCents)} em atraso`
          : "Sem atraso apontado no período",
      href: "/financeiro/operacao/receber",
      icon: ArrowDownRight,
      tone: (data.receivablesOverdueCents ?? 0) > 0 ? ("warning" as const) : ("success" as const),
    },
    {
      title: "Contas a pagar",
      value: money(data.payablesPendingCents),
      helper:
        (data.payablesOverdueCents ?? 0) > 0
          ? `${money(data.payablesOverdueCents)} vencidos`
          : "Sem vencimentos em atraso",
      href: "/financeiro/operacao/pagar",
      icon: ArrowUpRight,
      tone: (data.payablesOverdueCents ?? 0) > 0 ? ("warning" as const) : ("success" as const),
    },
    {
      title: "Dívida em aberto",
      value: money(data.debtBalanceCents),
      helper: "Saldo principal das operações ativas",
      href: "/financeiro/fluxo-caixa?dias=30",
      icon: Landmark,
      tone: "neutral" as const,
    },
  ];

  return (
    <div className="space-y-6 pb-8">
      <PageHeader
        eyebrow="Financeiro EVA"
        title="Visão financeira"
        description="Posição e prioridades financeiras; o resultado exibido não representa lucro líquido."
        meta={[
          { label: "Período", value: formatPeriodBR(period.start, period.end), tone: "info" },
          { label: "Dados", value: "Atualizados pela EVA", tone: "success" },
        ]}
        actions={
          <Button
            variant="outline"
            size="icon"
            className="size-10"
            onClick={() => void center.refetch()}
            disabled={center.isFetching}
            aria-label="Atualizar dados financeiros"
            title="Atualizar dados financeiros"
          >
            <RefreshCw className={center.isFetching ? "size-4 animate-spin" : "size-4"} />
          </Button>
        }
      />

      <FranchiseShareBasisPendingNotice />
      <ContractFinesManualCollectionNotice empresaId={context?.empresaId} />

      <section
        className="grid gap-4 md:grid-cols-2 xl:grid-cols-4"
        aria-label="Indicadores financeiros"
      >
        <MetricCard
          label="Receita líquida"
          value={money(netRevenue)}
          helper={`Receita bruta ${money(data.dre?.grossRevenueCents)}`}
          icon={CircleDollarSign}
          tone="info"
        />
        <MetricCard
          label="Margem de contribuição"
          value={`${margin}%`}
          helper={money(marginCents)}
          icon={ChartNoAxesCombined}
          tone="neutral"
        />
        <MetricCard
          label="Resultado gerencial parcial"
          value={money(result)}
          helper="Share de franquia pendente; não representa lucro líquido"
          icon={result >= 0 ? ArrowUpRight : ArrowDownRight}
          tone="neutral"
        />
        <MetricCard
          label="Unidades ativas"
          value={String(data.units?.length ?? 0)}
          helper="Operações incluídas na consolidação"
          icon={Building2}
          tone="neutral"
        />
      </section>

      <section className="grid gap-4 xl:grid-cols-3" aria-label="Prioridades financeiras">
        {priorities.map((priority) => {
          const Icon = priority.icon;
          return (
            <GlassCard key={priority.title} className="flex min-h-52 flex-col p-5">
              <div className="flex items-start justify-between gap-4">
                <span className="grid size-10 place-items-center rounded-lg bg-primary/10 text-primary">
                  <Icon className="size-5" aria-hidden="true" />
                </span>
                <StatusBadge tone={priority.tone}>
                  {priority.tone === "warning" ? "Atenção" : "Em dia"}
                </StatusBadge>
              </div>
              <p className="mt-5 text-sm text-muted-foreground">{priority.title}</p>
              <p className="mt-1 text-2xl font-semibold tracking-tight text-foreground">
                {priority.value}
              </p>
              <p className="mt-2 text-sm text-muted-foreground">{priority.helper}</p>
              <Button
                asChild
                variant="ghost"
                className="mt-auto -ml-3 w-fit px-3 text-primary hover:text-primary"
              >
                <Link to={priority.href}>Abrir área</Link>
              </Button>
            </GlassCard>
          );
        })}
      </section>

      <section className="grid gap-6 xl:grid-cols-[1.3fr_0.7fr]">
        <GlassCard className="p-5 sm:p-6">
          <div className="flex flex-wrap items-start justify-between gap-4">
            <div>
              <h2 className="text-base font-semibold">Próximas decisões</h2>
              <p className="mt-1 text-sm text-muted-foreground">
                Atalhos para a rotina financeira dentro da EVA.
              </p>
            </div>
            <StatusBadge tone="info">V11</StatusBadge>
          </div>
          <div className="mt-5 grid gap-3 sm:grid-cols-2">
            {[
              {
                title: "Operação",
                description: "Contratos, recebimentos, despesas e aprovações.",
                icon: WalletCards,
                href: "/financeiro/operacao",
              },
              {
                title: "Resultado e caixa",
                description: "DRE, centros e unidades da empresa.",
                icon: ChartNoAxesCombined,
                href: "/financeiro/dre",
              },
              {
                title: "Fluxo de caixa",
                description: "Entradas, saídas e previsão de 30 dias.",
                icon: Landmark,
                href: "/financeiro/fluxo-caixa?dias=30",
              },
              {
                title: "Pessoas",
                description: "Comissões, carteira, equipe e remuneração.",
                icon: ReceiptText,
                href: "/financeiro/pessoas",
              },
              {
                title: "Controle",
                description: "Auditoria, permissões e estados internos.",
                icon: CalendarClock,
                href: "/financeiro/controle",
              },
            ].map((destination) => {
              const Icon = destination.icon;
              return (
                <Link
                  key={destination.title}
                  to={destination.href}
                  className="group flex min-h-28 items-start gap-4 rounded-lg border border-border/70 bg-card/50 p-4 transition hover:border-primary/45 hover:bg-primary/[0.04]"
                >
                  <span className="grid size-9 shrink-0 place-items-center rounded-lg bg-muted text-primary">
                    <Icon className="size-4" aria-hidden="true" />
                  </span>
                  <span>
                    <span className="block font-medium text-foreground">{destination.title}</span>
                    <span className="mt-1 block text-sm leading-5 text-muted-foreground">
                      {destination.description}
                    </span>
                  </span>
                </Link>
              );
            })}
          </div>
        </GlassCard>

        <GlassCard className="p-5 sm:p-6">
          <div className="flex items-center gap-3">
            <CalendarClock className="size-5 text-primary" aria-hidden="true" />
            <div>
              <h2 className="font-semibold">Operação do período</h2>
              <p className="text-sm text-muted-foreground">Leitura rápida antes do fechamento.</p>
            </div>
          </div>
          <dl className="mt-6 space-y-4">
            <SummaryRow
              label="Disponível para receber"
              value={money(data.receivablesAvailableCents)}
            />
            <SummaryRow label="A pagar no período" value={money(data.payablesPendingCents)} />
            <SummaryRow label="Resultado parcial" value={money(result)} />
          </dl>
        </GlassCard>
      </section>
      {/* Atrás da flag eva.finance_payables_alerts: desligada, não aparece. */}
      {context?.empresaId ? <PayablesAlertsCard empresaId={context.empresaId} /> : null}
      {context?.empresaId ? <MonthCloseCard empresaId={context.empresaId} /> : null}
      {/* Atrás das flags eva.finance_estorno, eva.asaas_baixa_dinheiro e eva.finance_dinheiro_por_cnpj: desligadas, não aparecem. */}
      {context?.empresaId ? <RefundsCard empresaId={context.empresaId} /> : null}
      {context?.empresaId ? <CashReceiptsCard empresaId={context.empresaId} /> : null}
      {context?.empresaId ? <CnpjMoneyCard empresaId={context.empresaId} /> : null}
      {context?.empresaId ? (
        <PayoutApprovalsCard
          empresaId={context.empresaId}
          flagEnabled={hasEvaV11Flag(context, FLAG_BANK_PAYOUTS)}
        />
      ) : null}
      {context?.empresaId && hasEvaV11Flag(context, FLAG_BANK_PAYOUTS) ? (
        <SaleSplitCard empresaId={context.empresaId} />
      ) : null}
    </div>
  );
}

function SummaryRow({
  label,
  value,
  className = "",
}: {
  label: string;
  value: string;
  className?: string;
}) {
  return (
    <div className="flex items-center justify-between gap-4 border-b border-border/70 pb-4 last:border-0 last:pb-0">
      <dt className="text-sm text-muted-foreground">{label}</dt>
      <dd className={`font-semibold ${className}`}>{value}</dd>
    </div>
  );
}
