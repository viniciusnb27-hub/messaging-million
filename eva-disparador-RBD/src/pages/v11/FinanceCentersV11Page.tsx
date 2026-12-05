import { Building2, CircleDollarSign, Network, RefreshCw } from "lucide-react";
import { Button } from "@/components/ui/button";
import { GlassCard, MetricCard, PageHeader, StatusBadge } from "@/components/eva";
import {
  V11ReadModelEmpty,
  V11ReadModelError,
  V11ReadModelLoading,
} from "@/components/eva/V11ReadModelState";
import { useEvaV11Runtime } from "@/hooks/useEvaV11Runtime";
import { useEvaV11ReadModel } from "@/lib/eva/v11/api";
import {
  normalizeEvaFinanceCentersSummary,
  type EvaFinanceCentersSummary,
} from "@/lib/eva/v11/finance-centers";
import { FinanceCostCentersSection } from "@/pages/v11/finance-workspace/FinanceCostCentersSection";

export default function FinanceCentersV11Page() {
  const runtime = useEvaV11Runtime();
  const context = runtime.data;
  const centersQuery = useEvaV11ReadModel<EvaFinanceCentersSummary>({
    name: "eva_finance_centers_summary",
    args: context ? { p_empresa_id: context.empresaId } : {},
    enabled: Boolean(context),
    refetchInterval: 30_000,
  });

  if (runtime.isLoading || centersQuery.isLoading) return <V11ReadModelLoading />;
  if (centersQuery.isError) {
    return (
      <V11ReadModelError
        message={centersQuery.error instanceof Error ? centersQuery.error.message : undefined}
        onRetry={() => void centersQuery.refetch()}
      />
    );
  }

  const centers = normalizeEvaFinanceCentersSummary(centersQuery.data);
  if (!centers.centers.length) {
    return (
      <div className="space-y-6 pb-8">
        <PageHeader
          eyebrow="Financeiro EVA"
          title="Centros financeiros"
          description="Lucro e custo de cada negócio, rateio das contas compartilhadas e centros da empresa."
        />
        {context ? <FinanceCostCentersSection empresaId={context.empresaId} /> : null}
        <V11ReadModelEmpty description="Não há centros financeiros ativos para a empresa selecionada." />
      </div>
    );
  }

  return (
    <div className="space-y-6 pb-8">
      <PageHeader
        eyebrow="Financeiro EVA"
        title="Centros financeiros"
        description="Lucro e custo de cada negócio, rateio das contas compartilhadas e centros da empresa."
        meta={[{ label: "Fonte", value: "Dados da EVA", tone: "success" }]}
        actions={
          <Button
            variant="outline"
            size="icon"
            className="size-10"
            onClick={() => void centersQuery.refetch()}
            disabled={centersQuery.isFetching}
            aria-label="Atualizar centros financeiros"
            title="Atualizar centros financeiros"
          >
            <RefreshCw className={centersQuery.isFetching ? "size-4 animate-spin" : "size-4"} />
          </Button>
        }
      />

      {context ? <FinanceCostCentersSection empresaId={context.empresaId} /> : null}

      <section className="grid gap-4 md:grid-cols-2 xl:grid-cols-4" aria-label="Resumo dos centros">
        <MetricCard
          label="Centros ativos"
          value={String(centers.activeCount)}
          helper="Estrutura financeira disponivel"
          icon={Building2}
          tone="info"
        />
        <MetricCard
          label="Centros de custo"
          value={String(centers.costCenterCount)}
          helper="Acompanhamento de despesas"
          icon={CircleDollarSign}
          tone="neutral"
        />
        <MetricCard
          label="Centros de resultado"
          value={String(centers.profitCenterCount)}
          helper="Leitura de rentabilidade"
          icon={CircleDollarSign}
          tone="success"
        />
        <MetricCard
          label="Unidades vinculadas"
          value={String(centers.linkedBusinessUnitCount)}
          helper="Vinculos explicitamente informados"
          icon={Network}
          tone="neutral"
        />
      </section>

      <GlassCard className="overflow-hidden">
        <div className="flex flex-wrap items-start justify-between gap-4 border-b border-border/70 p-5">
          <div>
            <h2 className="font-semibold">Estrutura de centros</h2>
            <p className="mt-1 text-sm text-muted-foreground">
              Lista operacional somente para consulta.
            </p>
          </div>
          <StatusBadge tone="info">{centers.centers.length} cadastrados</StatusBadge>
        </div>
        <div className="divide-y divide-border/70">
          {centers.centers.map((center) => (
            <div
              key={center.id}
              className="grid gap-3 px-5 py-4 sm:grid-cols-[minmax(0,1fr)_auto] sm:items-center"
            >
              <div className="min-w-0">
                <div className="flex flex-wrap items-center gap-2">
                  <p className="font-medium text-foreground">{center.name}</p>
                  <StatusBadge tone={center.kind === "profit" ? "success" : "neutral"}>
                    {center.kindLabel}
                  </StatusBadge>
                </div>
                <p className="mt-1 text-sm text-muted-foreground">
                  Codigo {center.code}
                  {center.parentCenterId ? ` | Pai ${center.parentCenterId.slice(0, 8)}` : ""}
                </p>
              </div>
              <p className="text-sm text-muted-foreground sm:text-right">
                {center.businessUnitId
                  ? `Unidade ${center.businessUnitId.slice(0, 8)}`
                  : "Sem unidade vinculada"}
              </p>
            </div>
          ))}
        </div>
      </GlassCard>
    </div>
  );
}
