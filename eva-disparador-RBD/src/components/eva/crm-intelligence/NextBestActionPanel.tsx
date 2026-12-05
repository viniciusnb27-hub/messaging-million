import { GlassCard, StatusBadge } from "@/components/eva";
import type { EvaNextBestActions } from "@/hooks/useEvaCrmIntelligence";

export function NextBestActionPanel({ data }: { data?: EvaNextBestActions }) {
  if (!data) return <p className="text-sm text-muted-foreground">Nenhuma proposta disponível.</p>;
  if (!data.proposals?.length) {
    return (
      <p className="text-sm text-muted-foreground">Nenhuma proposta de próxima ação no momento.</p>
    );
  }
  return (
    <section aria-label="Next Best Action" className="space-y-3">
      <div>
        <h2 className="font-semibold">Next Best Action</h2>
        <p className="text-xs text-muted-foreground">
          Propostas somente leitura; qualquer mutação exige Command Bus e política humana.
        </p>
      </div>
      <div className="space-y-3">
        {data.proposals.map((proposal) => (
          <GlassCard key={proposal.proposalId} className="p-4">
            <div className="flex flex-wrap items-center justify-between gap-2">
              <p className="text-sm font-medium">{proposal.reason}</p>
              <StatusBadge tone="info">{proposal.priority}</StatusBadge>
            </div>
            <p className="mt-2 text-xs text-muted-foreground">
              Fonte: {proposal.source.authority} · confiança: {proposal.confidence} ·{" "}
              {proposal.policyState}
            </p>
          </GlassCard>
        ))}
      </div>
    </section>
  );
}
