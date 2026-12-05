import { Landmark, RefreshCw, WalletCards } from "lucide-react";
import { GlassCard, MetricCard, PageHeader, StatusBadge } from "@/components/eva";
import { Button } from "@/components/ui/button";
import { useEvaV11Runtime } from "@/hooks/useEvaV11Runtime";
import { formatMoneyCents } from "@/lib/eva/v11/format";
import { useAsaasBalanceRead } from "@/lib/eva/v11/api";

function formatTimestamp(value: string) {
  return new Intl.DateTimeFormat("pt-BR", {
    dateStyle: "short",
    timeStyle: "medium",
  }).format(new Date(value));
}

/** Current provider account balance, intentionally separate from EVA forecasts. */
export default function FinanceBalancesV11Page() {
  const runtime = useEvaV11Runtime();
  const balance = useAsaasBalanceRead(runtime.data?.empresaId);
  const data = balance.data;
  const error = balance.error instanceof Error ? balance.error.message : null;

  return (
    <div className="space-y-6 pb-8">
      <PageHeader
        eyebrow="Financeiro EVA"
        title="Saldos"
        description="Saldo disponível informado pela conta Asaas configurada para esta empresa. A consulta não cria cobrança, pagamento nem movimentação."
        actions={
          <Button
            variant="outline"
            size="sm"
            onClick={() => void balance.mutateAsync().catch(() => undefined)}
            disabled={runtime.isLoading || balance.isPending}
          >
            <RefreshCw className={balance.isPending ? "size-4 animate-spin" : "size-4"} />
            Atualizar saldo
          </Button>
        }
      />

      {data ? (
        <section className="grid gap-4 md:grid-cols-2" aria-label="Saldo da conta Asaas">
          <MetricCard
            label="Saldo disponível Asaas"
            value={formatMoneyCents(data.balanceCents)}
            helper={`Consultado em ${formatTimestamp(data.fetchedAt)}`}
            icon={WalletCards}
            tone={data.balanceCents < 0 ? "danger" : "success"}
          />
          <GlassCard className="p-5">
            <div className="flex items-start gap-3">
              <Landmark className="mt-0.5 size-5 text-primary" aria-hidden="true" />
              <div className="space-y-2">
                <div className="flex flex-wrap items-center gap-2">
                  <h2 className="font-semibold">Conta Asaas</h2>
                  <StatusBadge tone="success">Consulta protegida</StatusBadge>
                </div>
                <p className="text-sm text-muted-foreground">
                  Exibe o saldo retornado pela Asaas em BRL. Este valor não substitui a projeção de
                  caixa nem o ledger gerencial da EVA.
                </p>
              </div>
            </div>
          </GlassCard>
        </section>
      ) : (
        <GlassCard className="max-w-2xl p-5">
          <div className="flex items-start gap-3">
            <WalletCards className="mt-0.5 size-5 text-primary" aria-hidden="true" />
            <div>
              <h2 className="font-semibold">Saldo da conta Asaas</h2>
              <p className="mt-1 text-sm text-muted-foreground">
                {error ?? "Use “Atualizar saldo” para consultar a conta configurada."}
              </p>
            </div>
          </div>
        </GlassCard>
      )}
    </div>
  );
}
