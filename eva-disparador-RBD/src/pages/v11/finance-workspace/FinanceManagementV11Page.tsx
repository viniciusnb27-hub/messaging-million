import { Banknote, ChartNoAxesCombined, Landmark, PieChart, WalletCards } from "lucide-react";
import { Link } from "react-router-dom";
import { GlassCard, MetricCard, PageHeader, SectionTabs, StatusBadge } from "@/components/eva";
import { V11ReadModelError, V11ReadModelLoading } from "@/components/eva/V11ReadModelState";
import { FranchiseShareBasisPendingNotice } from "@/components/eva/FranchiseShareBasisPendingNotice";
import { useEvaV11Runtime } from "@/hooks/useEvaV11Runtime";
import { useEvaV11ReadModel } from "@/lib/eva/v11/api";
import {
  currentMonthRange,
  formatMoneyCents,
  formatPercent,
  formatPeriodBR,
} from "@/lib/eva/v11/format";
import type { EvaManagementDre } from "@/lib/eva/v11/read-models";
import { isHiddenWorkspaceHref } from "@/lib/eva/v11/hidden-workspaces";
import { TelasJuntadas } from "@/components/eva/TelasJuntadas";

type FinanceCommandCenter = {
  payablesPendingCents?: number;
  payablesOverdueCents?: number;
  receivablesAvailableCents?: number;
  receivablesOverdueCents?: number;
  debtBalanceCents?: number;
};

export function hasVisibleFinanceManagementValue(
  data: EvaManagementDre,
  financial: FinanceCommandCenter,
) {
  return [
    data.netRevenueCents,
    data.grossRevenueCents,
    data.contributionMarginCents,
    data.managementEbitdaCents,
    data.financialResultCents,
    data.managementResultCents,
    data.operatingExpensesCents,
    financial.payablesPendingCents,
    financial.payablesOverdueCents,
    financial.receivablesAvailableCents,
    financial.receivablesOverdueCents,
    financial.debtBalanceCents,
  ].some((value) => value !== null && value !== undefined && value !== 0);
}

/**
 * One reading of what is overdue for the alert badge, the same one the
 * metric cards show: payables past due and receivables in arrears.
 */
export function financeOverdueAlert(financial: FinanceCommandCenter) {
  const payables = (financial.payablesOverdueCents ?? 0) > 0;
  const receivables = (financial.receivablesOverdueCents ?? 0) > 0;
  if (payables && receivables)
    return { tone: "warning" as const, label: "Há contas a pagar e a receber em atraso" };
  if (payables) return { tone: "warning" as const, label: "Há contas a pagar vencidas" };
  if (receivables) return { tone: "warning" as const, label: "Há recebíveis em atraso" };
  return { tone: "success" as const, label: "Sem atraso apontado" };
}

export default function FinanceManagementV11Page() {
  const runtime = useEvaV11Runtime();
  const period = currentMonthRange();
  const context = runtime.data;
  const dre = useEvaV11ReadModel<EvaManagementDre>({
    name: "eva_management_dre",
    args: context
      ? {
          p_empresa_id: context.empresaId,
          p_period_start: period.start,
          p_period_end: period.end,
          p_business_unit_id: null,
        }
      : {},
    enabled: Boolean(context),
    refetchInterval: 30_000,
  });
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
    refetchInterval: 30_000,
  });

  if (runtime.isLoading || dre.isLoading || center.isLoading) return <V11ReadModelLoading />;
  if (dre.isError || center.isError) {
    const error = dre.error ?? center.error;
    return (
      <V11ReadModelError
        message={error instanceof Error ? error.message : undefined}
        onRetry={() => {
          void dre.refetch();
          void center.refetch();
        }}
      />
    );
  }

  const data = dre.data;
  const financial = center.data;
  if (!data || !financial) return null;
  const margin =
    data.netRevenueCents > 0 ? (data.contributionMarginCents * 100) / data.netRevenueCents : 0;
  const hasVisibleValues = hasVisibleFinanceManagementValue(data, financial);
  const overdueAlert = financeOverdueAlert(financial);

  return (
    <div className="space-y-6 pb-8">
      <PageHeader
        eyebrow="Financeiro EVA"
        title="Gestão financeira"
        description="Resultado, caixa previsto e compromissos organizados no mesmo contexto de empresa e período."
        meta={[
          { label: "Período", value: formatPeriodBR(period.start, period.end), tone: "info" },
          { label: "Lançamentos", value: "Mês ainda aberto", tone: "warning" },
        ]}
      />
      <TelasJuntadas parentHref="/financeiro/gestao" />

      <FranchiseShareBasisPendingNotice />

      <section className="grid gap-4 md:grid-cols-2 xl:grid-cols-4">
        <MetricCard
          label="Receita líquida"
          value={formatMoneyCents(data.netRevenueCents)}
          helper={`Bruta ${formatMoneyCents(data.grossRevenueCents)}`}
          icon={Banknote}
          tone="info"
        />
        <MetricCard
          label="Margem de contribuição"
          value={formatPercent(margin)}
          helper={formatMoneyCents(data.contributionMarginCents)}
          icon={ChartNoAxesCombined}
          tone="neutral"
        />
        <MetricCard
          label="Compromissos a pagar"
          value={formatMoneyCents(financial.payablesPendingCents)}
          helper={
            (financial.payablesOverdueCents ?? 0) > 0
              ? `${formatMoneyCents(financial.payablesOverdueCents)} vencidos`
              : "Sem vencimentos em atraso"
          }
          icon={WalletCards}
          tone={(financial.payablesOverdueCents ?? 0) > 0 ? "warning" : "neutral"}
        />
        <MetricCard
          label="Dívida em aberto"
          value={formatMoneyCents(financial.debtBalanceCents)}
          helper="Saldo principal das operações ativas"
          icon={Landmark}
          tone="neutral"
        />
      </section>

      {!hasVisibleValues ? (
        <GlassCard className="border-dashed p-5" aria-live="polite">
          <h2 className="font-semibold">Resumo sem valores financeiros no recorte</h2>
          <p className="mt-1 text-sm leading-6 text-muted-foreground">
            Todos os indicadores carregados estão em R$ 0,00 para esta empresa e competência. Isso
            pode indicar ausência de lançamentos ou valores que se compensam; confirme as operações
            antes do fechamento.
          </p>
        </GlassCard>
      ) : null}

      <SectionTabs
        title="Painéis de gestão"
        description="Cada leitura preserva o mesmo período e empresa selecionados."
        tabs={[
          {
            value: "resultado",
            label: "Resultado",
            content: (
              <GlassCard className="p-5">
                <dl className="grid gap-4 sm:grid-cols-2 lg:grid-cols-4">
                  <Metric
                    label="EBITDA gerencial"
                    value={formatMoneyCents(data.managementEbitdaCents)}
                  />
                  <Metric
                    label="Resultado financeiro"
                    value={formatMoneyCents(data.financialResultCents)}
                  />
                  <Metric
                    label="Resultado gerencial parcial"
                    value={formatMoneyCents(data.managementResultCents)}
                  />
                  <Metric
                    label="Despesas operacionais"
                    value={formatMoneyCents(data.operatingExpensesCents)}
                  />
                </dl>
              </GlassCard>
            ),
          },
          {
            value: "planejamento",
            label: "Planejamento",
            content: (
              <NavigationGrid
                items={[
                  {
                    title: "Fluxo de caixa",
                    description: "Entradas, saídas e previsão de 30 dias.",
                    href: "/financeiro/fluxo-caixa?dias=30",
                    icon: WalletCards,
                  },
                  {
                    title: "Orçamento",
                    description: "Planejado versus realizado por competência.",
                    href: "/financeiro/orcamento",
                    icon: PieChart,
                  },
                  {
                    title: "Dívidas",
                    description: "Vencimentos, saldo e compromissos ativos.",
                    href: "/financeiro/dividas",
                    icon: Landmark,
                  },
                ]}
              />
            ),
          },
          {
            value: "estrutura",
            label: "Estrutura",
            content: (
              <NavigationGrid
                items={[
                  {
                    title: "DRE",
                    description: "Análise completa do resultado por competência.",
                    href: "/financeiro/dre",
                    icon: ChartNoAxesCombined,
                  },
                  {
                    title: "Unidades",
                    description: "Consolidação por unidade econômica.",
                    href: "/financeiro/unidades",
                    icon: Banknote,
                  },
                ]}
              />
            ),
          },
        ]}
      />

      <GlassCard className="p-5">
        <div className="flex flex-wrap items-center justify-between gap-3">
          <div>
            <h2 className="font-semibold">Alertas da competência</h2>
            <p className="mt-1 text-sm text-muted-foreground">
              Pendências financeiras que merecem atenção antes do fechamento.
            </p>
          </div>
          <StatusBadge tone={overdueAlert.tone}>{overdueAlert.label}</StatusBadge>
        </div>
      </GlassCard>
    </div>
  );
}

function Metric({ label, value }: { label: string; value: string }) {
  return (
    <div className="eva-chip-surface rounded-xl p-4">
      <dt className="text-sm text-muted-foreground">{label}</dt>
      <dd className="mt-2 text-xl font-semibold text-foreground">{value}</dd>
    </div>
  );
}

function NavigationGrid({
  items,
}: {
  items: Array<{ title: string; description: string; href: string; icon: typeof WalletCards }>;
}) {
  return (
    <div className="grid gap-3 md:grid-cols-3">
      {items
        // Telas escondidas pelo dono (26/10) não aparecem no hub.
        .filter((item) => !isHiddenWorkspaceHref(item.href))
        .map((item) => {
          const Icon = item.icon;
          return (
            <Link
              key={item.title}
              to={item.href}
              className="group flex min-h-32 items-start gap-3 rounded-xl border border-border/70 bg-card/50 p-4 transition hover:border-primary/45 hover:bg-primary/[0.04]"
            >
              <span className="grid size-9 shrink-0 place-items-center rounded-lg bg-primary/10 text-primary">
                <Icon className="size-4" />
              </span>
              <span>
                <span className="font-medium text-foreground">{item.title}</span>
                <span className="mt-1 block text-sm leading-5 text-muted-foreground">
                  {item.description}
                </span>
              </span>
            </Link>
          );
        })}
    </div>
  );
}
