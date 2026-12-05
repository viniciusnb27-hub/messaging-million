import { useQuery } from "@tanstack/react-query";
import { Landmark } from "lucide-react";
import { GlassCard, MetricCard } from "@/components/eva/primitives";
import { Button } from "@/components/ui/button";
import { bankKindLabel, fetchFranchiseBalance } from "@/lib/eva/bank";
import { formatDateBR, formatMoneyCents } from "@/lib/eva/v11/format";

/** Saldo da franquia e linhas do extrato (flag eva.bank_payouts). */
export function FranchiseBankBalanceCard({ empresaId }: { empresaId: string }) {
  const balance = useQuery({
    queryKey: ["eva-franchise-balance", empresaId],
    queryFn: () => fetchFranchiseBalance(empresaId),
    retry: false,
  });
  const data = balance.data;

  if (balance.isLoading) {
    return <div className="h-32 animate-pulse rounded-lg bg-muted" aria-label="Carregando saldo" />;
  }
  if (balance.isError || !data) {
    return (
      <GlassCard className="flex flex-wrap items-center gap-3 p-5 text-sm">
        <span className="text-muted-foreground">Não foi possível carregar o saldo agora.</span>
        <Button size="sm" variant="outline" onClick={() => void balance.refetch()}>
          Tentar novamente
        </Button>
      </GlassCard>
    );
  }

  const negative = data.balanceCents < 0;
  return (
    <section className="space-y-4" aria-label="Saldo da franquia na conta">
      <MetricCard
        label="Saldo da franquia"
        value={formatMoneyCents(data.balanceCents)}
        helper={
          negative
            ? "Saldo negativo: a franquia deve este valor e ele será descontado dos próximos créditos."
            : "Valor a favor da franquia."
        }
        icon={Landmark}
        tone={negative ? "danger" : "success"}
      />
      <GlassCard className="p-5 sm:p-6">
        <h2 className="text-lg font-semibold">Extrato da conta</h2>
        {data.entries.length === 0 ? (
          <p className="mt-2 text-sm text-muted-foreground">Nenhum lançamento ainda.</p>
        ) : (
          <ul className="mt-2 divide-y divide-border/60">
            {data.entries.map((entry) => (
              <li key={entry.id} className="flex items-start justify-between gap-4 py-3 text-sm">
                <div className="min-w-0">
                  <p className="font-medium">{bankKindLabel(entry.kind)}</p>
                  {entry.saleLabel ? <p>{entry.saleLabel}</p> : null}
                  <p className="text-muted-foreground">
                    {formatDateBR(entry.createdAt)}
                    {entry.description ? ` · ${entry.description}` : ""}
                  </p>
                </div>
                <span
                  className={entry.amountCents < 0 ? "font-medium text-destructive" : "font-medium"}
                >
                  {formatMoneyCents(entry.amountCents)}
                </span>
              </li>
            ))}
          </ul>
        )}
      </GlassCard>
    </section>
  );
}
