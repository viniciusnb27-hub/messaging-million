import { BadgeDollarSign, Building2, ChartNoAxesCombined, WalletCards } from "lucide-react";
import { useState } from "react";
import { GlassCard, MetricCard, PageHeader, StatusBadge } from "@/components/eva";
import { ConsolidatedBiPanel } from "@/components/eva/ConsolidatedBiPanel";
import { ChannelReturnPanel } from "@/components/eva/ChannelReturnPanel";
import { FranchiseShareBasisPendingNotice } from "@/components/eva/FranchiseShareBasisPendingNotice";
import {
  V11ReadModelEmpty,
  V11ReadModelError,
  V11ReadModelLoading,
} from "@/components/eva/V11ReadModelState";
import { useEvaV11Runtime } from "@/hooks/useEvaV11Runtime";
import { FILTER_BAR_DEFAULT, FilterBar, type FilterBarValue } from "@/components/eva/ds";
import {
  MONTH_PERIOD_OPTIONS,
  monthEndForPeriod,
  monthStartForPeriod,
} from "@/lib/eva/diretoria-filters";
import { useEvaV11ReadModel } from "@/lib/eva/v11/api";
import { formatMoneyCents } from "@/lib/eva/v11/format";
import type { EvaExecutiveBiSummary } from "@/lib/eva/v11/read-models";

// A EVA é central; "franchise" é o nome técnico antigo das revendas.
const UNIT_TYPE_LABELS: Record<string, string> = {
  corporate_owned: "EVA (sede)",
  franchise_external: "Revenda",
  franchise_like: "Revenda",
  shared: "Compartilhada",
  project: "Projeto",
};

const CONSOLIDATION_LABELS: Record<string, string> = {
  full: "consolida tudo",
  management_only: "só resultado gerencial",
  none: "fora da consolidação",
};

function monthLabel(isoDate: string) {
  const [year, month] = isoDate.split("-").map(Number);
  const label = new Date(year, (month ?? 1) - 1, 1).toLocaleDateString("pt-BR", {
    month: "long",
    year: "numeric",
  });
  return label.charAt(0).toUpperCase() + label.slice(1);
}

// O BI fecha por mês: o filtro de período vale "Este mês" ou "Mês anterior".
const BI_FILTER_DEFAULT: FilterBarValue = { ...FILTER_BAR_DEFAULT, periodo: "mes" };

/**
 * `embedded`: bloco no fim do DRE (/financeiro/dre). Sem o cabeçalho de página nem o aviso da base de
 * revendas (o DRE já tem os dois); o painel consolidado segue atrás de ownerCLevel.
 */
export default function ExecutiveBiV11Page({ embedded = false }: { embedded?: boolean } = {}) {
  const runtime = useEvaV11Runtime();
  const empresaId = runtime.data?.empresaId ?? null;
  const [filters, setFilters] = useState<FilterBarValue>(BI_FILTER_DEFAULT);
  const period = {
    start: monthStartForPeriod(filters.periodo),
    end: monthEndForPeriod(filters.periodo),
  };
  const bi = useEvaV11ReadModel<EvaExecutiveBiSummary>({
    name: "eva_executive_bi_summary",
    args: {
      p_empresa_id: empresaId,
      p_period_start: period.start,
      p_period_end: period.end,
    },
    enabled: Boolean(empresaId),
    refetchInterval: 30_000,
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

  if (runtime.isLoading) {
    return (
      <div className="space-y-6 pb-8">
        {filterBar}
        <V11ReadModelLoading />
      </div>
    );
  }

  const data = bi.data;
  const units = data?.units ?? [];
  // eva_executive_bi_summary returns managementResultCents per unit once
  // migration 20261019150000 is applied; until then the ranking shows no money.
  const hasUnitResults = units.some((unit) => typeof unit.managementResultCents === "number");

  return (
    <div className={embedded ? "space-y-6" : "space-y-6 pb-8"}>
      {embedded ? (
        <div>
          <h2 className="text-lg font-semibold">BI executivo</h2>
          <p className="mt-1 text-sm text-muted-foreground">
            Resultado do mês por produto e por canal, com o consolidado da EVA e das revendas.
            Período: {monthLabel(period.start)}.
          </p>
        </div>
      ) : (
        <PageHeader
          eyebrow="Empresa"
          title="BI executivo"
          description="Resultado do mês por produto e por canal. Enquanto a base de participação das revendas estiver pendente, o resultado não é lucro líquido."
          meta={[{ label: "Período", value: monthLabel(period.start), tone: "info" }]}
          actions={<StatusBadge tone="warning">Base de revenda pendente</StatusBadge>}
        />
      )}

      {filterBar}

      {runtime.data?.ownerCLevel ? <ConsolidatedBiPanel monthStart={period.start} /> : null}

      <ChannelReturnPanel empresaId={empresaId} start={period.start} end={period.end} />

      {embedded ? null : <FranchiseShareBasisPendingNotice />}

      {bi.isLoading ? (
        <V11ReadModelLoading />
      ) : bi.isError ? (
        <V11ReadModelError
          message={bi.error instanceof Error ? bi.error.message : undefined}
          onRetry={() => void bi.refetch()}
        />
      ) : !data?.dre ? (
        <V11ReadModelEmpty description="O resultado financeiro ainda não tem dados para esta empresa neste mês. Os números aparecem assim que houver lançamentos financeiros." />
      ) : (
        <>
          <section className="grid gap-4 md:grid-cols-2 xl:grid-cols-4">
            <MetricCard
              label="Receita líquida"
              value={formatMoneyCents(data.dre.netRevenueCents)}
              helper={`Bruta ${formatMoneyCents(data.dre.grossRevenueCents)}`}
              icon={BadgeDollarSign}
              tone="info"
            />
            <MetricCard
              label="Margem de contribuição"
              value={formatMoneyCents(data.dre.contributionMarginCents)}
              helper="Antes das despesas operacionais"
              icon={ChartNoAxesCombined}
              tone="neutral"
            />
            <MetricCard
              label="Resultado gerencial parcial"
              value={formatMoneyCents(data.dre.managementResultCents)}
              helper={`EBITDA ${formatMoneyCents(data.dre.managementEbitdaCents)}`}
              icon={WalletCards}
              tone="neutral"
            />
            <MetricCard
              label="Unidades acompanhadas"
              value={units.length}
              helper="Sede da EVA e revendas"
              icon={Building2}
              tone="neutral"
            />
          </section>

          <GlassCard className="overflow-hidden p-0">
            <div className="border-b border-border/70 px-6 py-5">
              <h2 className="text-lg font-semibold">Sede e revendas</h2>
              <p className="mt-1 text-sm text-muted-foreground">
                {hasUnitResults
                  ? "Ordenadas pelo resultado gerencial parcial do mês."
                  : "O resultado por revenda ainda não é calculado pelo BI; os valores acima são da EVA inteira."}
              </p>
            </div>
            <div className="divide-y divide-border/60">
              {[...units]
                .sort((a, b) => (b.managementResultCents ?? 0) - (a.managementResultCents ?? 0))
                .map((unit) => (
                  <div
                    key={unit.id}
                    className="flex flex-col gap-1 px-6 py-4 sm:flex-row sm:items-center sm:justify-between"
                  >
                    <div>
                      <p className="font-medium">{unit.name}</p>
                      <p className="text-xs text-muted-foreground">
                        {UNIT_TYPE_LABELS[unit.unitType] ?? unit.unitType}
                        {unit.consolidationMode
                          ? ` · ${CONSOLIDATION_LABELS[unit.consolidationMode] ?? unit.consolidationMode}`
                          : ""}
                      </p>
                    </div>
                    {typeof unit.managementResultCents === "number" ? (
                      <div className="sm:text-right">
                        <p className="font-semibold tabular-nums">
                          {formatMoneyCents(unit.managementResultCents)}
                        </p>
                        {typeof unit.contributionMarginCents === "number" ? (
                          <p className="text-xs text-muted-foreground tabular-nums">
                            Margem de contribuição {formatMoneyCents(unit.contributionMarginCents)}
                          </p>
                        ) : null}
                      </div>
                    ) : null}
                  </div>
                ))}
              {!units.length ? (
                <div className="px-6 py-10 text-center text-sm text-muted-foreground">
                  Nenhuma revenda cadastrada neste escopo.
                </div>
              ) : null}
            </div>
          </GlassCard>
        </>
      )}
    </div>
  );
}
