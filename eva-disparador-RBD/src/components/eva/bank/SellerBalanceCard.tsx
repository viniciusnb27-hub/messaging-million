import { useQuery } from "@tanstack/react-query";
import { CalendarClock, CalendarDays, CalendarRange, Wallet } from "lucide-react";
import { Link } from "react-router-dom";
import { CancelledSalesNote } from "@/components/eva/bank/CancelledSalesNote";
import { GlassCard, MetricCard } from "@/components/eva/primitives";
import { Button } from "@/components/ui/button";
import { fetchBankAccount, fetchSellerBalance } from "@/lib/eva/bank";
import { formatMoneyCents } from "@/lib/eva/v11/format";

/** Caixinhas de saldo do vendedor (flag eva.bank_payouts). Desligada, o pai nem monta o cartão. */
export function SellerBalanceCard({ empresaId }: { empresaId: string }) {
  const balance = useQuery({
    queryKey: ["eva-seller-balance", empresaId],
    queryFn: () => fetchSellerBalance(empresaId),
    retry: false,
  });
  const account = useQuery({
    queryKey: ["eva-bank-my-account"],
    queryFn: fetchBankAccount,
    retry: false,
  });
  const data = balance.data;

  if (balance.isLoading) {
    return <div className="h-32 animate-pulse rounded-lg bg-muted" aria-label="Carregando saldo" />;
  }
  if (balance.isError || !data) {
    return (
      <GlassCard className="flex flex-wrap items-center gap-3 p-5 text-sm">
        <span className="text-muted-foreground">Não foi possível carregar seu saldo agora.</span>
        <Button size="sm" variant="outline" onClick={() => void balance.refetch()}>
          Tentar novamente
        </Button>
      </GlassCard>
    );
  }
  if (!data.enabled) return null;

  return (
    <section className="space-y-4" aria-label="Meu saldo">
      {account.data && !account.data.pixKeyMasked ? (
        <GlassCard className="flex flex-wrap items-center justify-between gap-3 p-5 text-sm">
          <span>Cadastre sua chave Pix para receber suas comissões.</span>
          <Button asChild size="sm">
            <Link to="/settings">Cadastrar chave Pix</Link>
          </Button>
        </GlassCard>
      ) : null}

      <div className="grid gap-4 md:grid-cols-2 xl:grid-cols-4">
        <MetricCard
          label="A liberar neste mês"
          value={formatMoneyCents(data.currentMonthCents)}
          helper="Libera quando o cliente paga e o gatilho do seu contrato é atingido"
          icon={CalendarClock}
        />
        <MetricCard
          label="A liberar no próximo mês"
          value={formatMoneyCents(data.nextMonthCents)}
          helper="Previsão: depende do pagamento do cliente"
          icon={CalendarDays}
        />
        <MetricCard
          label="A liberar no terceiro mês"
          value={formatMoneyCents(data.thirdMonthCents)}
          helper="Previsão: depende do pagamento do cliente"
          icon={CalendarRange}
        />
        <MetricCard
          label="Liberado para saque"
          value={formatMoneyCents(data.releasedCents)}
          helper="Total que a EVA já transferiu para a sua conta"
          icon={Wallet}
          tone="success"
        />
      </div>

      {account.data ? <CancelledSalesNote account={account.data} /> : null}
      {!data.franchiseSeller ? (
        <p role="note" className="text-sm text-muted-foreground">
          A previsão por mês aparece para quem vende por uma franquia.
        </p>
      ) : null}
    </section>
  );
}
