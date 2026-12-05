import { Gauge, Layers3, Target, UsersRound } from "lucide-react";
import { useMutation, useQueryClient } from "@tanstack/react-query";
import { useEffect, useState } from "react";
import { GlassCard, MetricCard, PageHeader } from "@/components/eva";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { toast } from "sonner";
import { parseMoneyToCents, formatCentsForInput } from "@/lib/eva/revenda-share-view";
import { hasEvaV11Capability } from "@/lib/eva/v11/runtime";
import {
  V11ReadModelEmpty,
  V11ReadModelError,
  V11ReadModelLoading,
} from "@/components/eva/V11ReadModelState";
import { FILTER_BAR_DEFAULT, FilterBar, type FilterBarValue } from "@/components/eva/ds";
import { useEvaV11Runtime } from "@/hooks/useEvaV11Runtime";
import { MONTH_PERIOD_OPTIONS, monthStartForPeriod } from "@/lib/eva/diretoria-filters";
import { callEvaV11Command, useEvaV11ReadModel } from "@/lib/eva/v11/api";
import { formatDateBR, formatMoneyCents, formatPercent } from "@/lib/eva/v11/format";
import {
  buildGoalsView,
  formatGoalKey,
  formatGoalOwnerType,
  NET_REVENUE_GOAL_METRIC,
  netRevenueGoalTarget,
  normalizeGoalsSummary,
  type EvaGoalsSummary,
} from "@/lib/eva/v11/goals";

// As metas são mensais: o filtro de período vale "Este mês" ou "Mês anterior".
const GOALS_FILTER_DEFAULT: FilterBarValue = { ...FILTER_BAR_DEFAULT, periodo: "mes" };

/** Meta de receita líquida do mês: a que o cartão da Visão geral compara com a receita do DRE. */
function NetRevenueGoalCard({
  empresaId,
  periodMonth,
  currentCents,
  canManage,
}: {
  empresaId: string;
  periodMonth: string;
  currentCents: number | null;
  canManage: boolean;
}) {
  const queryClient = useQueryClient();
  const [value, setValue] = useState(currentCents ? formatCentsForInput(currentCents) : "");
  const [error, setError] = useState<string | null>(null);
  useEffect(() => {
    setValue(currentCents ? formatCentsForInput(currentCents) : "");
  }, [currentCents, periodMonth]);

  const save = useMutation({
    mutationFn: (targetCents: number) =>
      callEvaV11Command("eva_company_goal_set", {
        p_empresa_id: empresaId,
        p_period_month: periodMonth,
        p_target_cents: targetCents,
        p_reason: "Meta de receita líquida definida na tela Metas",
      }),
    onSuccess: () => {
      toast.success("Meta de receita líquida salva");
      setError(null);
      void queryClient.invalidateQueries({ queryKey: ["eva-v11", "eva_goals_summary"] });
    },
    onError: (failure) =>
      setError(failure instanceof Error ? failure.message : "Não foi possível salvar a meta."),
  });

  const submit = () => {
    const cents = parseMoneyToCents(value);
    if (cents === null || cents <= 0) {
      setError("Informe um valor em reais, por exemplo 50.000,00.");
      return;
    }
    setError(null);
    save.mutate(cents);
  };

  return (
    <GlassCard className="p-6">
      <h2 className="text-lg font-semibold">Receita líquida do mês × meta</h2>
      <p className="mt-1 text-sm text-muted-foreground">
        Esta é a meta que a Visão geral compara com a receita líquida do mês.
        {currentCents
          ? ` Meta atual: ${formatMoneyCents(currentCents)}.`
          : " Ainda não há meta definida neste mês."}
      </p>
      {canManage ? (
        <div className="mt-4 flex flex-col gap-3 sm:flex-row sm:items-start">
          <div className="w-full sm:max-w-xs">
            <Input
              inputMode="decimal"
              aria-label="Meta de receita líquida do mês, em reais"
              placeholder="50.000,00"
              value={value}
              onChange={(event) => setValue(event.target.value)}
            />
            {error ? (
              <p role="alert" className="mt-2 text-sm text-destructive">
                {error}
              </p>
            ) : null}
          </div>
          <Button type="button" onClick={submit} disabled={save.isPending}>
            {save.isPending ? "Salvando..." : "Salvar meta"}
          </Button>
        </div>
      ) : null}
    </GlassCard>
  );
}

export default function GoalsV11Page() {
  const runtime = useEvaV11Runtime();
  const empresaId = runtime.data?.empresaId;
  const [filters, setFilters] = useState<FilterBarValue>(GOALS_FILTER_DEFAULT);
  const period = { start: monthStartForPeriod(filters.periodo) };
  const goals = useEvaV11ReadModel<EvaGoalsSummary>({
    name: "eva_goals_summary",
    args: {
      p_empresa_id: empresaId,
      p_period_month: period.start,
    },
    enabled: Boolean(empresaId),
  });

  const filterBar = (
    <FilterBar
      value={filters}
      onChange={setFilters}
      empresaOptions={[]}
      donoOptions={[]}
      periodOptions={MONTH_PERIOD_OPTIONS}
      defaults={{ periodo: "mes" }}
      hide={["empresa", "canal", "dono", "status"]}
    />
  );

  if (runtime.isLoading || goals.isLoading) {
    return (
      <div className="space-y-6 pb-8">
        {filterBar}
        <V11ReadModelLoading />
      </div>
    );
  }
  if (goals.isError) {
    return (
      <div className="space-y-6 pb-8">
        {filterBar}
        <V11ReadModelError
          message={goals.error instanceof Error ? goals.error.message : undefined}
          onRetry={() => void goals.refetch()}
        />
      </div>
    );
  }

  const summary = normalizeGoalsSummary(goals.data);
  // A meta de receita líquida da empresa tem cartão próprio; os totais abaixo são das metas
  // comerciais (vendedores, equipes e unidades) e não misturam esse indicador.
  const view = buildGoalsView({
    ...summary,
    assignments: summary.assignments.filter(
      (assignment) => assignment.metricKey !== NET_REVENUE_GOAL_METRIC,
    ),
  });
  const goalCard = empresaId ? (
    <NetRevenueGoalCard
      empresaId={empresaId}
      periodMonth={summary.periodMonth ?? period.start}
      currentCents={netRevenueGoalTarget(summary)}
      canManage={hasEvaV11Capability(runtime.data, "goals.manage")}
    />
  ) : null;
  if (!view.metrics.assignmentCount) {
    return (
      <div className="space-y-6 pb-8">
        <PageHeader
          eyebrow="Gestão"
          title="Metas"
          description="Metas comerciais do mês por responsável e indicador."
        />
        {filterBar}
        {goalCard}
        <V11ReadModelEmpty
          title="Nenhuma outra meta neste mês"
          description="As metas mensais dos vendedores de cada revenda são definidas pelo responsável da revenda, em Minha Unidade → Equipe, e valem para a comissão do vendedor CLT."
        />
      </div>
    );
  }

  const periodMonth = summary.periodMonth ?? period.start;

  return (
    <div className="space-y-6 pb-8">
      <PageHeader
        eyebrow="Gestão"
        title="Metas"
        description="Metas comerciais do mês por responsável e indicador."
        meta={[{ label: "Mês", value: formatDateBR(periodMonth).slice(3), tone: "info" }]}
      />

      {filterBar}

      {goalCard}

      <section className="grid gap-4 md:grid-cols-2 xl:grid-cols-4">
        <MetricCard
          label="Meta ajustada"
          value={formatMoneyCents(view.metrics.effectiveTargetCents)}
          helper="Considera a rampa vigente"
          icon={Target}
          tone="info"
        />
        <MetricCard
          label="Meta planejada"
          value={formatMoneyCents(view.metrics.targetCents)}
          helper="Antes dos ajustes de rampa"
          icon={Layers3}
          tone="neutral"
        />
        <MetricCard
          label="Responsáveis"
          value={view.metrics.ownerCount}
          helper={`${view.metrics.assignmentCount} metas ativas`}
          icon={UsersRound}
          tone="success"
        />
        <MetricCard
          label="Rampa média"
          value={formatPercent(view.metrics.averageRampPercent)}
          helper="Média das metas vigentes"
          icon={Gauge}
          tone={view.metrics.averageRampPercent >= 100 ? "success" : "warning"}
        />
      </section>

      <section className="grid gap-4 xl:grid-cols-[minmax(0,1.35fr)_minmax(0,0.85fr)]">
        <GlassCard className="overflow-hidden p-0">
          <div className="border-b border-border/70 px-6 py-5">
            <h2 className="text-lg font-semibold">Metas por indicador</h2>
            <p className="mt-1 text-sm text-muted-foreground">
              Total de cada indicador comercial no mês.
            </p>
          </div>
          <div className="divide-y divide-border/60">
            {view.byMetric.map((metric) => (
              <div
                key={metric.metricKey}
                className="grid gap-3 px-6 py-4 sm:grid-cols-[minmax(0,1fr)_auto_auto] sm:items-center"
              >
                <div>
                  <p className="font-medium">{formatGoalKey(metric.metricKey)}</p>
                  <p className="mt-1 text-xs text-muted-foreground">
                    {metric.ownerCount} responsáveis em {metric.assignmentCount} metas
                  </p>
                </div>
                <div className="text-left sm:text-right">
                  <p className="text-xs text-muted-foreground">Planejada</p>
                  <p className="font-medium">{formatMoneyCents(metric.targetCents)}</p>
                </div>
                <div className="text-left sm:text-right">
                  <p className="text-xs text-muted-foreground">Ajustada</p>
                  <p className="font-semibold">{formatMoneyCents(metric.effectiveTargetCents)}</p>
                </div>
              </div>
            ))}
          </div>
        </GlassCard>

        <GlassCard className="overflow-hidden p-0">
          <div className="border-b border-border/70 px-6 py-5">
            <h2 className="text-lg font-semibold">Cobertura</h2>
            <p className="mt-1 text-sm text-muted-foreground">
              Distribuição por tipo de responsável.
            </p>
          </div>
          <div className="divide-y divide-border/60">
            {view.byOwnerType.map((ownerType) => (
              <div key={ownerType.ownerType} className="px-6 py-4">
                <div className="flex items-start justify-between gap-4">
                  <div>
                    <p className="font-medium">{formatGoalOwnerType(ownerType.ownerType)}</p>
                    <p className="mt-1 text-xs text-muted-foreground">
                      {ownerType.ownerCount} responsáveis em {ownerType.assignmentCount} metas
                    </p>
                  </div>
                  <div className="text-right">
                    <p className="font-semibold">
                      {formatMoneyCents(ownerType.effectiveTargetCents)}
                    </p>
                    <p className="text-xs text-muted-foreground">
                      de {formatMoneyCents(ownerType.targetCents)}
                    </p>
                  </div>
                </div>
              </div>
            ))}
          </div>
        </GlassCard>
      </section>
    </div>
  );
}
