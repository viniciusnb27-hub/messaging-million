import { useState } from "react";
import { useQuery } from "@tanstack/react-query";
import { GlassCard, StatusBadge } from "@/components/eva/primitives";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { createRpcCaller } from "@/lib/eva/rpc";
import { formatMoneyCents } from "@/lib/eva/v11/format";
import {
  formatCnpj,
  ownerKindLabel,
  readCnpjMoneySummary,
  type CnpjMoneyTotals,
} from "@/lib/eva/finance/cnpj-money";

const rpc = createRpcCaller("eva_finance_cnpj_money_rpc_failed");

function currentMonth(): string {
  const now = new Date();
  return `${now.getFullYear()}-${String(now.getMonth() + 1).padStart(2, "0")}`;
}

function Totals({ title, value }: { title: string; value: CnpjMoneyTotals }) {
  return (
    <div className="rounded-lg border border-border/60 p-4">
      <h3 className="text-sm font-semibold">{title}</h3>
      <dl className="mt-2 grid grid-cols-2 gap-2 text-sm">
        <dt className="text-muted-foreground">Receita do mês</dt>
        <dd className="text-right tabular-nums">{formatMoneyCents(value.revenueCents)}</dd>
        <dt className="text-muted-foreground">Recebido no mês</dt>
        <dd className="text-right tabular-nums">{formatMoneyCents(value.receivedCents)}</dd>
        <dt className="text-muted-foreground">A receber</dt>
        <dd className="text-right tabular-nums">{formatMoneyCents(value.openCents)}</dd>
        <dt className="text-muted-foreground">Já vencido</dt>
        <dd className="text-right tabular-nums">{formatMoneyCents(value.overdueCents)}</dd>
      </dl>
    </div>
  );
}

/**
 * Dinheiro por CNPJ: só para o dono da Eva (o banco recusa os demais e o cartão some).
 * Separa o dinheiro próprio (conta da plataforma) do dinheiro de cliente (conta do CNPJ dele).
 */
export function CnpjMoneyCard({ empresaId }: { empresaId: string }) {
  const [month, setMonth] = useState(currentMonth);
  const summary = useQuery({
    queryKey: ["eva-finance-cnpj-money", empresaId, month],
    retry: false,
    queryFn: async () =>
      readCnpjMoneySummary(
        await rpc("eva_finance_cnpj_money_summary", {
          p_empresa_id: empresaId,
          p_period_month: `${month}-01`,
        }),
      ),
  });
  // Sem acesso (não é o dono) ou flag desligada: nada aparece, a tela fica como hoje.
  // Erro de rede mostra "Tentar novamente".
  const denied =
    summary.isError && /access_denied/.test(String((summary.error as Error)?.message ?? ""));
  const data = summary.data;
  if (denied || summary.isLoading || (data && !data.enabled)) return null;
  return (
    <GlassCard className="p-5 md:p-6">
      <div className="flex flex-col gap-3 sm:flex-row sm:items-end sm:justify-between">
        <div>
          <h2 className="text-lg font-semibold">Dinheiro por CNPJ</h2>
          <p className="text-sm text-muted-foreground">
            Receita, recebido e a receber de cada empresa, separando o dinheiro próprio do dinheiro
            de cliente.
          </p>
        </div>
        <label className="flex flex-col gap-1 text-sm">
          <span className="text-muted-foreground">Mês</span>
          <Input
            type="month"
            value={month}
            onChange={(event) => event.target.value && setMonth(event.target.value)}
            className="w-full sm:w-44"
            aria-label="Mês do painel por CNPJ"
          />
        </label>
      </div>
      {summary.isError || !data ? (
        <div className="mt-6 flex flex-col items-start gap-3">
          <p className="text-sm text-muted-foreground">Não foi possível carregar o painel.</p>
          <Button variant="outline" size="sm" onClick={() => summary.refetch()}>
            Tentar novamente
          </Button>
        </div>
      ) : (
        <>
          <div className="mt-5 grid gap-4 md:grid-cols-2">
            <Totals title="Dinheiro próprio" value={data.own} />
            <Totals title="Dinheiro de cliente" value={data.customer} />
          </div>
          {data.rows.length === 0 ? (
            <p className="mt-5 text-sm text-muted-foreground">Nenhum valor neste mês.</p>
          ) : (
            <ul className="mt-5 divide-y divide-border/60">
              {data.rows.map((row) => (
                <li key={row.key} className="grid gap-2 py-3 text-sm md:grid-cols-[1.4fr_1fr]">
                  <div>
                    <p className="font-medium">{row.legalName}</p>
                    <p className="text-muted-foreground">
                      {formatCnpj(row.legalDocument)} · {row.empresaName}
                    </p>
                    <StatusBadge
                      tone={row.ownerKind === "customer" ? "info" : "success"}
                      className="mt-1"
                    >
                      {ownerKindLabel(row)}
                    </StatusBadge>
                  </div>
                  <dl className="grid grid-cols-2 gap-1">
                    <dt className="text-muted-foreground">Receita</dt>
                    <dd className="text-right tabular-nums">
                      {formatMoneyCents(row.revenueCents)}
                    </dd>
                    <dt className="text-muted-foreground">Recebido</dt>
                    <dd className="text-right tabular-nums">
                      {formatMoneyCents(row.receivedCents)}
                    </dd>
                    <dt className="text-muted-foreground">A receber</dt>
                    <dd className="text-right tabular-nums">{formatMoneyCents(row.openCents)}</dd>
                  </dl>
                </li>
              ))}
            </ul>
          )}
        </>
      )}
    </GlassCard>
  );
}
