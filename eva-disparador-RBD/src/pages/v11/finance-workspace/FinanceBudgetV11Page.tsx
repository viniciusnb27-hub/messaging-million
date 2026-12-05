import { ChartNoAxesCombined, CircleDollarSign, RefreshCw, Scale } from "lucide-react";
import { Button } from "@/components/ui/button";
import { GlassCard, MetricCard, PageHeader, StatusBadge, SurfaceHint } from "@/components/eva";
import { FranchiseShareBasisPendingNotice } from "@/components/eva/FranchiseShareBasisPendingNotice";
import { V11ReadModelError, V11ReadModelLoading } from "@/components/eva/V11ReadModelState";
import { useEvaV11Runtime } from "@/hooks/useEvaV11Runtime";
import { useEvaV11ReadModel } from "@/lib/eva/v11/api";
import { currentMonthRange, formatMoneyCents, formatPercent } from "@/lib/eva/v11/format";
import { formatPeriodMonth } from "@/lib/eva/revenda-share-view";

type FinanceBudgetSummary = {
  periodMonth?: string;
  budgetCents?: number;
  actualCents?: number;
  varianceCents?: number;
  variancePercent?: number;
  dataQualityStatus?: "attention" | "ok";
  franchiseShareBasisStatus?: "pending_verified_nf_lsx_basis";
};

export default function FinanceBudgetV11Page() {
  const runtime = useEvaV11Runtime();
  const context = runtime.data;
  const period = currentMonthRange();
  const budgetQuery = useEvaV11ReadModel<FinanceBudgetSummary>({
    name: "eva_budget_vs_actual",
    args: context
      ? { p_empresa_id: context.empresaId, p_period_month: period.start, p_business_unit_id: null }
      : {},
    enabled: Boolean(context),
    refetchInterval: 30_000,
  });
  if (runtime.isLoading || budgetQuery.isLoading) return <V11ReadModelLoading />;
  if (budgetQuery.isError)
    return (
      <V11ReadModelError
        message={budgetQuery.error instanceof Error ? budgetQuery.error.message : undefined}
        onRetry={() => void budgetQuery.refetch()}
      />
    );
  const budget = budgetQuery.data;
  if (!budget) return null;
  const budgetCents = budget.budgetCents ?? 0;
  const actualCents = budget.actualCents ?? 0;
  const varianceCents = budget.varianceCents ?? 0;
  const variancePercent = budget.variancePercent ?? 0;
  const basisPending = budget.franchiseShareBasisStatus === "pending_verified_nf_lsx_basis";
  const isZeroState = !basisPending && budgetCents === 0 && actualCents === 0;

  return (
    <div className="space-y-6 pb-8">
      <PageHeader
        eyebrow="Financeiro EVA"
        title="Orçamento e realizado"
        description={
          basisPending
            ? "Comparação parcial do planejado e realizado; a participação de franquia ainda não tem base verificada."
            : "Comparação gerencial do planejado e realizado na competência atual."
        }
        meta={[
          {
            label: "Competência",
            value: formatPeriodMonth(budget.periodMonth ?? period.start),
            tone: "info",
          },
          {
            label: "Base",
            value: basisPending ? "Parcial" : "Competência consolidada",
            tone: basisPending ? "info" : "success",
          },
        ]}
        actions={
          <Button
            variant="outline"
            size="icon"
            className="size-10"
            onClick={() => void budgetQuery.refetch()}
            disabled={budgetQuery.isFetching}
            aria-label="Atualizar orçamento"
            title="Atualizar orçamento"
          >
            <RefreshCw className={budgetQuery.isFetching ? "size-4 animate-spin" : "size-4"} />
          </Button>
        }
      />
      {basisPending ? <FranchiseShareBasisPendingNotice /> : null}
      <section
        className="grid gap-4 md:grid-cols-2 xl:grid-cols-4"
        aria-label="Resumo de orçamento"
      >
        <MetricCard
          label="Orçado"
          value={formatMoneyCents(budgetCents)}
          helper="Linhas de orçamento da competência"
          icon={CircleDollarSign}
          tone="info"
        />
        <MetricCard
          label={basisPending ? "Realizado parcial" : "Realizado"}
          value={formatMoneyCents(actualCents)}
          helper={
            basisPending
              ? "Sem os lançamentos de participação de franquia pendentes de verificação"
              : "Despesas reconhecidas na competência"
          }
          icon={ChartNoAxesCombined}
          tone="neutral"
        />
        <MetricCard
          label={basisPending ? "Variação parcial" : "Variação"}
          value={formatMoneyCents(varianceCents)}
          helper={basisPending ? "Comparação incompleta" : "Orçado menos realizado"}
          icon={Scale}
          tone={basisPending ? "neutral" : varianceCents >= 0 ? "success" : "warning"}
        />
        <MetricCard
          label={basisPending ? "Variação percentual parcial" : "Variação percentual"}
          value={formatPercent(variancePercent)}
          helper={basisPending ? "Comparação incompleta" : "Comparativo da competência"}
          icon={ChartNoAxesCombined}
          tone={basisPending ? "neutral" : variancePercent <= 0 ? "success" : "warning"}
        />
      </section>
      {isZeroState ? (
        <GlassCard className="border-dashed p-5" aria-live="polite">
          <h2 className="font-semibold">Competência sem orçamento ou realizado</h2>
          <p className="mt-1 text-sm leading-6 text-muted-foreground">
            A competência retornou R$ 0,00 para orçamento e realizado. Este é um estado válido e não
            representa falha de carregamento; confirme a existência de lançamentos e linhas de
            orçamento antes do fechamento.
          </p>
        </GlassCard>
      ) : (
        <GlassCard className="flex flex-wrap items-center justify-between gap-4 p-5">
          <div>
            <h2 className="font-semibold">Leitura da competência</h2>
            <p className="mt-1 text-sm text-muted-foreground">
              O indicador compara os valores reconhecidos pela EVA no mesmo escopo de empresa.
            </p>
          </div>
          <StatusBadge tone={basisPending ? "neutral" : varianceCents >= 0 ? "success" : "warning"}>
            {basisPending
              ? "Base parcial"
              : varianceCents >= 0
                ? "Dentro do orçamento"
                : "Acima do orçamento"}
          </StatusBadge>
        </GlassCard>
      )}
      <SurfaceHint
        title="Leitura gerencial"
        description="Não há edição de orçamento, lançamento financeiro ou integração externa nesta tela."
      />
    </div>
  );
}
