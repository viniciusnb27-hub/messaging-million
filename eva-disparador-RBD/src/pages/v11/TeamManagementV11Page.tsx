import { Building2, Network, UserRoundCheck, UsersRound } from "lucide-react";
import { GlassCard, MetricCard, PageHeader } from "@/components/eva";
import { CollaboratorBenefitCard } from "@/components/eva/CollaboratorBenefitCard";
import {
  V11ReadModelEmpty,
  V11ReadModelError,
  V11ReadModelLoading,
} from "@/components/eva/V11ReadModelState";
import { useEvaV11Runtime } from "@/hooks/useEvaV11Runtime";
import { useEvaV11ReadModel } from "@/lib/eva/v11/api";
import {
  buildTeamManagementView,
  normalizeTeamManagementSummary,
  type EvaTeamManagementSummary,
} from "@/lib/eva/v11/team-management";

export default function TeamManagementV11Page() {
  const runtime = useEvaV11Runtime();
  const empresaId = runtime.data?.empresaId;
  const team = useEvaV11ReadModel<EvaTeamManagementSummary>({
    name: "eva_team_management_summary",
    args: { p_empresa_id: empresaId },
    enabled: Boolean(empresaId),
  });

  if (runtime.isLoading || team.isLoading) return <V11ReadModelLoading />;
  if (team.isError) {
    return (
      <V11ReadModelError
        message={team.error instanceof Error ? team.error.message : undefined}
        onRetry={() => void team.refetch()}
      />
    );
  }

  const view = buildTeamManagementView(normalizeTeamManagementSummary(team.data));
  if (!view.metrics.activeUnits && !view.metrics.activePeople) {
    return (
      <div className="space-y-6 pb-8">
        <PageHeader
          eyebrow="Gestão"
          title="Equipe"
          description="Unidades, cargos e quem responde a quem na empresa selecionada."
        />
        <V11ReadModelEmpty description="Ainda não há unidades ou cargos ativos nesta empresa. Os cargos são criados quando a equipe é cadastrada em Usuários ou na unidade da revenda." />
      </div>
    );
  }

  return (
    <div className="space-y-6 pb-8">
      <PageHeader
        eyebrow="Gestão"
        title="Equipe"
        description="Unidades, cargos e quem responde a quem na empresa selecionada."
      />

      <section className="grid gap-4 md:grid-cols-2 xl:grid-cols-4">
        <MetricCard
          label="Pessoas ativas"
          value={view.metrics.activePeople}
          helper={
            view.metrics.activePositions === view.metrics.activePeople
              ? "Com cargo vigente"
              : `${view.metrics.activePositions} cargos vigentes (quem tem dois cargos conta uma vez)`
          }
          icon={UsersRound}
          tone="info"
        />
        <MetricCard
          label="Unidades ativas"
          value={view.metrics.activeUnits}
          helper="Estrutura organizacional"
          icon={Building2}
          tone="neutral"
        />
        <MetricCard
          label="Lideranças"
          value={view.metrics.leadershipPositions}
          helper="Cargos com liderados"
          icon={UserRoundCheck}
          tone="success"
        />
        <MetricCard
          label="Sem unidade"
          value={view.metrics.unassignedPeople}
          helper="Precisam de vínculo com uma unidade"
          icon={Network}
          tone={view.metrics.unassignedPeople ? "warning" : "neutral"}
        />
      </section>

      <section className="grid gap-4 xl:grid-cols-[minmax(0,0.9fr)_minmax(0,1.6fr)]">
        <GlassCard className="p-0">
          <div className="border-b border-border/70 px-6 py-5">
            <h2 className="text-lg font-semibold">Unidades</h2>
            <p className="mt-1 text-sm text-muted-foreground">
              Cobertura atual da estrutura organizacional.
            </p>
          </div>
          <div className="divide-y divide-border/60">
            {view.units.map((unit) => (
              <div key={unit.id} className="px-6 py-4">
                <div className="flex items-start justify-between gap-4">
                  <div>
                    <p className="font-medium">{unit.name}</p>
                    <p className="mt-1 text-xs text-muted-foreground">
                      {unit.unitType ?? "Unidade"}
                      {unit.code ? " - " + unit.code : ""}
                    </p>
                  </div>
                  <span className="text-sm font-semibold text-foreground">{unit.peopleCount}</span>
                </div>
              </div>
            ))}
          </div>
        </GlassCard>

        <GlassCard className="overflow-hidden p-0">
          <div className="border-b border-border/70 px-6 py-5">
            <h2 className="text-lg font-semibold">Cargos e reporte</h2>
            <p className="mt-1 text-sm text-muted-foreground">
              Pessoas ativas, unidade e responsável imediato.
            </p>
          </div>
          <div className="divide-y divide-border/60">
            {view.people.map((person) => (
              <div
                key={person.positionId}
                className="grid gap-3 px-6 py-4 sm:grid-cols-[minmax(0,1fr)_minmax(0,0.8fr)_minmax(0,0.8fr)] sm:items-center"
              >
                <div className="min-w-0">
                  <p className="truncate font-medium">{person.name}</p>
                  <p className="truncate text-xs text-muted-foreground">
                    {person.title ?? person.positionKey ?? "Cargo sem título"}
                  </p>
                </div>
                <p className="text-sm text-muted-foreground">{person.unitName}</p>
                <p className="text-sm text-muted-foreground">
                  {person.managerName ?? "Sem gestor"}
                </p>
              </div>
            ))}
          </div>
        </GlassCard>
      </section>

      {empresaId ? (
        <CollaboratorBenefitCard
          empresaId={empresaId}
          canGrant={runtime.data?.ownerCLevel === true}
        />
      ) : null}
    </div>
  );
}
