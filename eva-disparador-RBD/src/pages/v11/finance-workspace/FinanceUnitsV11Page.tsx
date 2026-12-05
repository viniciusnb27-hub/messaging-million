import { Building2, Network, RefreshCw, Store } from "lucide-react";
import { Button } from "@/components/ui/button";
import { GlassCard, MetricCard, PageHeader, StatusBadge, SurfaceHint } from "@/components/eva";
import {
  V11ReadModelEmpty,
  V11ReadModelError,
  V11ReadModelLoading,
} from "@/components/eva/V11ReadModelState";
import { useEvaV11Runtime } from "@/hooks/useEvaV11Runtime";
import { useEvaV11ReadModel } from "@/lib/eva/v11/api";
import { formatPercent } from "@/lib/eva/v11/format";

type FinanceBusinessUnit = {
  id?: string;
  code?: string;
  name?: string;
  unitType?: string;
  consolidationMode?: string;
  ownershipPercent?: number;
};

type FinanceBusinessUnitsSummary = {
  units?: FinanceBusinessUnit[];
};

function unitTypeLabel(value: string | undefined) {
  const labels: Record<string, string> = {
    company: "Unidade própria",
    franchise_external: "Franquia externa",
    franchise_like: "Unidade franqueada",
  };
  return labels[value ?? ""] ?? "Unidade econômica";
}

function consolidationLabel(value: string | undefined) {
  const labels: Record<string, string> = {
    consolidated: "Consolidada",
    equity: "Equivalência patrimonial",
    standalone: "Independente",
  };
  return labels[value ?? ""] ?? "Consolidação não informada";
}

export default function FinanceUnitsV11Page() {
  const runtime = useEvaV11Runtime();
  const context = runtime.data;
  const unitsQuery = useEvaV11ReadModel<FinanceBusinessUnitsSummary>({
    name: "eva_business_units_summary",
    args: context ? { p_empresa_id: context.empresaId } : {},
    enabled: Boolean(context),
    refetchInterval: 30_000,
  });

  if (runtime.isLoading || unitsQuery.isLoading) return <V11ReadModelLoading />;
  if (unitsQuery.isError) {
    return (
      <V11ReadModelError
        message={unitsQuery.error instanceof Error ? unitsQuery.error.message : undefined}
        onRetry={() => void unitsQuery.refetch()}
      />
    );
  }

  const units = (unitsQuery.data?.units ?? []).filter((unit) => unit.id && unit.name);
  if (!units.length) {
    return (
      <div className="space-y-6 pb-8">
        <PageHeader
          eyebrow="Financeiro EVA"
          title="Unidades econômicas"
          description="Estrutura ativa da empresa para leitura de consolidação e escopo financeiro."
        />
        <V11ReadModelEmpty description="Não há unidades econômicas ativas para a empresa selecionada." />
      </div>
    );
  }

  const franchiseCount = units.filter((unit) => unit.unitType?.startsWith("franchise")).length;
  const consolidatedCount = units.filter(
    (unit) => unit.consolidationMode === "consolidated",
  ).length;

  return (
    <div className="space-y-6 pb-8">
      <PageHeader
        eyebrow="Financeiro EVA"
        title="Unidades econômicas"
        description="Estrutura ativa da empresa para leitura de consolidação e escopo financeiro."
        meta={[
          { label: "Escopo", value: "Empresa selecionada", tone: "info" },
          { label: "Base", value: "Estrutura consolidada", tone: "success" },
        ]}
        actions={
          <Button
            variant="outline"
            size="icon"
            className="size-10"
            onClick={() => void unitsQuery.refetch()}
            disabled={unitsQuery.isFetching}
            aria-label="Atualizar unidades econômicas"
            title="Atualizar unidades econômicas"
          >
            <RefreshCw className={unitsQuery.isFetching ? "size-4 animate-spin" : "size-4"} />
          </Button>
        }
      />

      <section
        className="grid gap-4 md:grid-cols-2 xl:grid-cols-3"
        aria-label="Resumo das unidades"
      >
        <MetricCard
          label="Unidades ativas"
          value={String(units.length)}
          helper="Disponíveis no escopo selecionado"
          icon={Building2}
          tone="info"
        />
        <MetricCard
          label="Franquias e similares"
          value={String(franchiseCount)}
          helper="Classificadas na estrutura atual"
          icon={Store}
          tone="neutral"
        />
        <MetricCard
          label="Consolidadas"
          value={String(consolidatedCount)}
          helper="Participam da visão consolidada"
          icon={Network}
          tone="success"
        />
      </section>

      <section className="grid gap-4 lg:grid-cols-2">
        {units.map((unit) => (
          <GlassCard key={unit.id} className="p-5">
            <div className="flex flex-wrap items-start justify-between gap-3">
              <div>
                <p className="font-semibold">{unit.name}</p>
                <p className="mt-1 text-sm text-muted-foreground">
                  Código {unit.code?.trim() || "não informado"}
                </p>
              </div>
              <StatusBadge tone="info">{unitTypeLabel(unit.unitType)}</StatusBadge>
            </div>
            <dl className="mt-5 grid gap-4 sm:grid-cols-2">
              <div>
                <dt className="text-sm text-muted-foreground">Consolidação</dt>
                <dd className="mt-1 font-medium">{consolidationLabel(unit.consolidationMode)}</dd>
              </div>
              <div>
                <dt className="text-sm text-muted-foreground">Participação informada</dt>
                <dd className="mt-1 font-medium">
                  {typeof unit.ownershipPercent === "number"
                    ? formatPercent(unit.ownershipPercent)
                    : "Não informada"}
                </dd>
              </div>
            </dl>
          </GlassCard>
        ))}
      </section>

      <SurfaceHint
        title="Consulta de estrutura"
        description="Esta tela não altera unidades, percentuais ou regras de consolidação. A EVA mantém as decisões financeiras no fluxo autorizado do servidor."
      />
    </div>
  );
}
