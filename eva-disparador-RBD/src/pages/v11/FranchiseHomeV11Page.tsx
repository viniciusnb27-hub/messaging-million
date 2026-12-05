import { Building2, HandCoins, ScrollText, ShieldCheck, UsersRound } from "lucide-react";
import { GlassCard, MetricCard, PageHeader, StatusBadge } from "@/components/eva";
import {
  V11ReadModelEmpty,
  V11ReadModelError,
  V11ReadModelLoading,
} from "@/components/eva/V11ReadModelState";
import { useEvaV11Runtime } from "@/hooks/useEvaV11Runtime";
import { useEvaV11ReadModel } from "@/lib/eva/v11/api";
import { formatMoneyCents } from "@/lib/eva/v11/format";
import {
  buildFranchiseUnitView,
  normalizeFranchiseUnitSummary,
} from "@/lib/eva/v11/franchise-unit";
import { buildFranchiseWorkspaceBranding } from "@/lib/eva/v11/franchise-workspace-branding";

export default function FranchiseHomeV11Page() {
  const runtime = useEvaV11Runtime();
  const empresaId = runtime.data?.empresaId;
  const unitId = runtime.data?.primaryBusinessUnitId ?? null;
  const unit = useEvaV11ReadModel<unknown>({
    name: "eva_unit_360",
    args: { p_empresa_id: empresaId, p_business_unit_id: unitId },
    enabled: Boolean(empresaId && unitId),
    refetchInterval: 30_000,
  });

  if (runtime.isLoading || unit.isLoading) return <V11ReadModelLoading />;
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
          title="Minha Unidade"
          description="Clientes, vendas e equipe da unidade vinculada ao seu acesso."
        />
        <V11ReadModelEmpty description="Nenhuma franquia está vinculada a este usuário. A EVA mantém o acesso restrito a vínculos explícitos." />
      </div>
    );
  }
  if (unit.isError) {
    return (
      <V11ReadModelError
        message={unit.error instanceof Error ? unit.error.message : undefined}
        onRetry={() => void unit.refetch()}
      />
    );
  }

  const summary = normalizeFranchiseUnitSummary(unit.data);
  if (!summary) {
    return (
      <div className="space-y-6 pb-8">
        <PageHeader
          eyebrow="Franquia"
          title="Minha Unidade"
          description="Clientes, vendas e equipe da unidade vinculada ao seu acesso."
        />
        <V11ReadModelEmpty description="A unidade ainda não possui dados operacionais para este acesso." />
      </div>
    );
  }
  const view = buildFranchiseUnitView(summary);
  const branding = buildFranchiseWorkspaceBranding({
    unitId: view.unit.id,
    unitName: view.unit.name,
    unitCode: view.unit.code,
  });
  return (
    <div className="space-y-6 pb-8">
      <PageHeader
        eyebrow={branding.eyebrow}
        title="Minha Unidade"
        description={`${branding.description} Clientes, vendas e equipe pertencem somente à unidade vinculada.`}
        meta={[{ label: "Unidade", value: view.unit.name, tone: "info" }]}
      />

      <section className="grid gap-4 md:grid-cols-2 xl:grid-cols-4">
        <MetricCard
          label="Equipe ativa"
          value={view.activeTeam.length}
          helper="Pessoas vinculadas à unidade"
          icon={UsersRound}
          tone="info"
        />
        <MetricCard
          label="Clientes vinculados"
          value={view.customers.total}
          helper={`${view.customers.activeContracts} contrato(s) ativo(s)`}
          icon={Building2}
          tone="neutral"
        />
        <MetricCard
          label="Carteira contratada"
          value={formatMoneyCents(view.customers.grossContractedCents)}
          helper="Valor bruto dos contratos vinculados"
          icon={ScrollText}
          tone="success"
        />
        <MetricCard
          label="Participação de franquia"
          value="30% do lucro"
          helper="Prévia do mês em Financeiro; crédito e repasse pausados até a conciliação"
          icon={HandCoins}
          tone="warning"
        />
      </section>

      <section className="grid gap-4 xl:grid-cols-[minmax(0,1.15fr)_minmax(0,0.85fr)]">
        <GlassCard className="overflow-hidden p-0">
          <div className="border-b border-border/70 px-6 py-5">
            <h2 className="text-lg font-semibold">Equipe da unidade</h2>
            <p className="mt-1 text-sm text-muted-foreground">
              Vendedores e responsáveis ativos vinculados ao escopo desta franquia.
            </p>
          </div>
          <div className="divide-y divide-border/60">
            {view.activeTeam.length ? (
              view.activeTeam.map((member) => (
                <div
                  key={member.userId}
                  className="flex items-center justify-between gap-4 px-6 py-4"
                >
                  <p className="min-w-0 truncate font-medium">{member.name}</p>
                  <StatusBadge tone="success">Ativo</StatusBadge>
                </div>
              ))
            ) : (
              <p className="px-6 py-8 text-sm text-muted-foreground">
                Nenhum membro ativo vinculado.
              </p>
            )}
          </div>
        </GlassCard>

        <GlassCard className="p-6">
          <h2 className="text-lg font-semibold">Participação e base econômica</h2>
          <p className="mt-1 text-sm leading-6 text-muted-foreground">
            A participação é calculada todo mês com as referências aprovadas de imposto e de custo
            LSX por vida. O crédito e o repasse ficam pausados até a NF da MobiMedical e o custo LSX
            do período serem conciliados.
          </p>
          <dl className="mt-5 space-y-4 text-sm">
            <div className="flex items-center justify-between gap-4">
              <dt className="text-muted-foreground">Regra</dt>
              <dd className="text-right font-semibold text-foreground">
                30% × (recebido − imposto − LSX por vida)
              </dd>
            </div>
            <div className="flex items-center justify-between gap-4">
              <dt className="text-muted-foreground">Cálculo do mês</dt>
              <dd className="font-semibold text-warning">Prévia</dd>
            </div>
            <div className="flex items-center justify-between gap-4">
              <dt className="text-muted-foreground">Crédito de participação</dt>
              <dd className="font-semibold text-foreground">Bloqueado</dd>
            </div>
            <div className="flex items-center justify-between gap-4">
              <dt className="text-muted-foreground">Repasse</dt>
              <dd className="font-semibold text-foreground">Bloqueado</dd>
            </div>
          </dl>
          <div className="mt-5 flex gap-2 rounded-xl bg-muted/50 p-3 text-xs text-muted-foreground">
            <ShieldCheck className="size-4 shrink-0 text-primary" aria-hidden="true" />
            Esta visão não amplia o escopo para outras franquias ou para o consolidado corporativo.
          </div>
        </GlassCard>
      </section>
    </div>
  );
}
