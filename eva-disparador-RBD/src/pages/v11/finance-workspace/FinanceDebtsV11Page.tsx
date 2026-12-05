import { CalendarClock, Landmark, RefreshCw, WalletCards } from "lucide-react";
import { Button } from "@/components/ui/button";
import { GlassCard, MetricCard, PageHeader, StatusBadge, SurfaceHint } from "@/components/eva";
import {
  V11ReadModelEmpty,
  V11ReadModelError,
  V11ReadModelLoading,
} from "@/components/eva/V11ReadModelState";
import { useEvaV11Runtime } from "@/hooks/useEvaV11Runtime";
import { useEvaV11ReadModel } from "@/lib/eva/v11/api";
import { formatMoneyCents } from "@/lib/eva/v11/format";

type FinanceDebt = {
  id?: string;
  lender?: string;
  type?: string;
  principalCents?: number;
  maturityDate?: string | null;
};
type FinanceDebtSummary = { balanceCents?: number; debts?: FinanceDebt[] };

function formatDate(value: string | null | undefined) {
  if (!value) return "Sem vencimento informado";
  return new Intl.DateTimeFormat("pt-BR", { dateStyle: "medium" }).format(
    new Date(`${value}T12:00:00`),
  );
}

export default function FinanceDebtsV11Page() {
  const runtime = useEvaV11Runtime();
  const context = runtime.data;
  const debtsQuery = useEvaV11ReadModel<FinanceDebtSummary>({
    name: "eva_debt_summary",
    args: context ? { p_empresa_id: context.empresaId, p_business_unit_id: null } : {},
    enabled: Boolean(context),
    refetchInterval: 30_000,
  });
  if (runtime.isLoading || debtsQuery.isLoading) return <V11ReadModelLoading />;
  if (debtsQuery.isError)
    return (
      <V11ReadModelError
        message={debtsQuery.error instanceof Error ? debtsQuery.error.message : undefined}
        onRetry={() => void debtsQuery.refetch()}
      />
    );

  const debts = (debtsQuery.data?.debts ?? []).filter((debt) => debt.id);
  if (!debts.length)
    return (
      <div className="space-y-6 pb-8">
        <PageHeader
          eyebrow="Financeiro EVA"
          title="Dívidas e compromissos"
          description="Leitura dos saldos ativos e respectivos vencimentos, sem gerar pagamentos ou renegociações."
        />
        <V11ReadModelEmpty description="Não há dívidas ativas no escopo financeiro selecionado." />
      </div>
    );
  const nextMaturity = debts
    .map((debt) => debt.maturityDate)
    .filter((value): value is string => Boolean(value))
    .sort()[0];

  return (
    <div className="space-y-6 pb-8">
      <PageHeader
        eyebrow="Financeiro EVA"
        title="Dívidas e compromissos"
        description="Leitura dos saldos ativos e respectivos vencimentos, sem gerar pagamentos ou renegociações."
        meta={[
          { label: "Escopo", value: "Empresa selecionada", tone: "info" },
          { label: "Base", value: "Compromissos consolidados", tone: "success" },
        ]}
        actions={
          <Button
            variant="outline"
            size="icon"
            className="size-10"
            onClick={() => void debtsQuery.refetch()}
            disabled={debtsQuery.isFetching}
            aria-label="Atualizar dívidas"
            title="Atualizar dívidas"
          >
            <RefreshCw className={debtsQuery.isFetching ? "size-4 animate-spin" : "size-4"} />
          </Button>
        }
      />
      <section className="grid gap-4 md:grid-cols-2 xl:grid-cols-3" aria-label="Resumo das dívidas">
        <MetricCard
          label="Saldo em aberto"
          value={formatMoneyCents(debtsQuery.data?.balanceCents ?? 0)}
          helper="Saldo consolidado das operações ativas"
          icon={Landmark}
          tone="warning"
        />
        <MetricCard
          label="Compromissos ativos"
          value={String(debts.length)}
          helper="Registros com status ativo"
          icon={WalletCards}
          tone="neutral"
        />
        <MetricCard
          label="Próximo vencimento"
          value={nextMaturity ? formatDate(nextMaturity) : "Não informado"}
          helper="Conforme os compromissos cadastrados"
          icon={CalendarClock}
          tone="info"
        />
      </section>
      <GlassCard className="overflow-hidden">
        <div className="border-b border-border/70 p-5">
          <h2 className="font-semibold">Compromissos ativos</h2>
          <p className="mt-1 text-sm text-muted-foreground">
            Valores originais e vencimentos disponíveis para acompanhamento gerencial.
          </p>
        </div>
        <div className="divide-y divide-border/70">
          {debts.map((debt) => (
            <div
              key={debt.id}
              className="grid gap-3 px-5 py-4 sm:grid-cols-[minmax(0,1fr)_auto] sm:items-center"
            >
              <div>
                <div className="flex flex-wrap items-center gap-2">
                  <p className="font-medium">{debt.lender?.trim() || "Credor não informado"}</p>
                  <StatusBadge tone="neutral">
                    {debt.type?.trim() || "Compromisso financeiro"}
                  </StatusBadge>
                </div>
                <p className="mt-1 text-sm text-muted-foreground">
                  Vencimento {formatDate(debt.maturityDate)}
                </p>
              </div>
              <p className="font-semibold sm:text-right">
                {formatMoneyCents(debt.principalCents ?? 0)}
              </p>
            </div>
          ))}
        </div>
      </GlassCard>
      <SurfaceHint
        title="Sem efeito externo"
        description="A consulta não cria dívidas, pagamentos, transferências ou chamadas a instituições financeiras."
      />
    </div>
  );
}
