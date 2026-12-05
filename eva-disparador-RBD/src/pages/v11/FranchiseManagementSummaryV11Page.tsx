import { Building2, Store, UsersRound } from "lucide-react";
import { Link } from "react-router-dom";
import { GlassCard, MetricCard, PageHeader, StatusBadge } from "@/components/eva";
import { FranchiseShareBasisPendingNotice } from "@/components/eva/FranchiseShareBasisPendingNotice";
import {
  V11ReadModelEmpty,
  V11ReadModelError,
  V11ReadModelLoading,
} from "@/components/eva/V11ReadModelState";
import { useEvaV11Runtime } from "@/hooks/useEvaV11Runtime";
import { useEvaV11ReadModel } from "@/lib/eva/v11/api";
import { normalizeFranchiseManagementSummary } from "@/lib/eva/v11/franchise-read-models";

export default function FranchiseManagementSummaryV11Page() {
  const runtime = useEvaV11Runtime();
  const empresaId = runtime.data?.empresaId ?? null;
  const summary = useEvaV11ReadModel<unknown>({
    name: "eva_franchise_management_summary",
    args: { p_empresa_id: empresaId },
    enabled: Boolean(empresaId),
    refetchInterval: 30_000,
  });

  if (runtime.isLoading || summary.isLoading) return <V11ReadModelLoading />;
  if (summary.isError) {
    return (
      <V11ReadModelError
        message={summary.error instanceof Error ? summary.error.message : undefined}
        onRetry={() => void summary.refetch()}
      />
    );
  }
  const data = normalizeFranchiseManagementSummary(summary.data);
  if (!data) {
    return (
      <div className="space-y-6 pb-8">
        <PageHeader
          eyebrow="Gestão"
          title="Franquias"
          description="Todas as franquias ativas da empresa, com responsável e carteira."
        />
        <V11ReadModelEmpty description="Ainda não há franquias cadastradas nesta empresa." />
      </div>
    );
  }

  const withoutOwner = data.franchises.filter((row) => !row.franchiseOwnerUserId).length;
  const customers = data.franchises.reduce((sum, row) => sum + (row.customerCount ?? 0), 0);
  return (
    <div className="space-y-6 pb-8">
      <PageHeader
        eyebrow="Gestão"
        title="Franquias"
        description="Todas as franquias ativas da empresa, com responsável e carteira."
        actions={
          <Link
            to="/gestao/equipe?aba=revendas"
            className="inline-flex rounded-lg border border-border px-3 py-2 text-sm font-medium hover:bg-muted"
          >
            Cadastrar revenda
          </Link>
        }
      />
      {data.shareBasisStatus !== "verified" ? <FranchiseShareBasisPendingNotice /> : null}
      <section className="grid gap-4 md:grid-cols-3">
        <MetricCard
          label="Franquias ativas"
          value={data.franchises.length}
          helper="Unidades externas e similares"
          icon={Store}
          tone="info"
        />
        <MetricCard
          label="Clientes nas franquias"
          value={customers}
          helper="Clientes com vínculo ativo"
          icon={UsersRound}
          tone="neutral"
        />
        <MetricCard
          label="Sem responsável"
          value={withoutOwner}
          helper="Franquias sem dono atribuído"
          icon={Building2}
          tone={withoutOwner > 0 ? "warning" : "success"}
        />
      </section>
      <GlassCard className="overflow-hidden p-0">
        {data.franchises.length ? (
          <div className="divide-y divide-border/60">
            {data.franchises.map((row) => (
              <div
                key={row.id}
                className="flex flex-wrap items-center justify-between gap-3 px-5 py-4"
              >
                <div className="min-w-0">
                  <p className="truncate font-medium">{row.name}</p>
                  <p className="mt-1 text-sm text-muted-foreground">
                    {row.code ?? "sem código"} · {row.customerCount} cliente(s)
                  </p>
                </div>
                <StatusBadge tone={row.franchiseOwnerUserId ? "success" : "warning"}>
                  {row.franchiseOwnerUserId ? "Com responsável" : "Sem responsável"}
                </StatusBadge>
              </div>
            ))}
          </div>
        ) : (
          <p className="px-5 py-7 text-sm text-muted-foreground">
            Nenhuma franquia ativa cadastrada.
          </p>
        )}
      </GlassCard>
    </div>
  );
}
