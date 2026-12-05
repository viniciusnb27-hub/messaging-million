import { useMemo, useState } from "react";
import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { Download, FileText, Lock } from "lucide-react";
import { GlassCard } from "@/components/eva/primitives";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { createRpcCaller } from "@/lib/eva/rpc";
import {
  buildMonthCloseCsv,
  buildMonthClosePdf,
  centsToBRL,
  dreRows,
  monthCloseFileName,
  monthLabel,
  type MonthCloseReport,
} from "@/lib/eva/finance/month-close-export";

const rpc = createRpcCaller("eva_month_close_rpc_failed");

function previousMonth(): string {
  const now = new Date();
  const d = new Date(now.getFullYear(), now.getMonth() - 1, 1);
  return `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, "0")}`;
}

function download(blob: Blob, name: string) {
  const url = URL.createObjectURL(blob);
  const a = document.createElement("a");
  a.href = url;
  a.download = name;
  a.click();
  setTimeout(() => URL.revokeObjectURL(url), 1000);
}

/**
 * Fechamento do mês (item 15 da rodada da noite). Componente isolado: entra na tela
 * Financeiro quando a frente que refaz essa tela abrir o espaço (ver noite-n4.md).
 */
export function MonthCloseCard({ empresaId }: { empresaId: string }) {
  const [month, setMonth] = useState(previousMonth);
  const periodMonth = `${month}-01`;
  const queryClient = useQueryClient();
  const queryKey = useMemo(
    () => ["eva-month-close", empresaId, periodMonth],
    [empresaId, periodMonth],
  );

  const report = useQuery({
    queryKey,
    enabled: Boolean(empresaId && month),
    retry: false,
    queryFn: () =>
      rpc<MonthCloseReport>("eva_finance_month_close_report", {
        p_empresa_id: empresaId,
        p_period_month: periodMonth,
      }),
  });

  const freeze = useMutation({
    mutationFn: () =>
      rpc("eva_finance_month_close_freeze", {
        p_empresa_id: empresaId,
        p_period_month: periodMonth,
        p_reason: `Fechamento de ${monthLabel(periodMonth)}`,
      }),
    onSuccess: () => queryClient.invalidateQueries({ queryKey }),
  });

  const data = report.data;

  return (
    <GlassCard className="p-5 md:p-6">
      <div className="flex flex-col gap-3 sm:flex-row sm:items-end sm:justify-between">
        <div>
          <h2 className="text-lg font-semibold">Fechamento do mês</h2>
          <p className="text-sm text-muted-foreground">
            {data?.closed
              ? `Fechado (versão ${data.closed.version})`
              : data?.monthEnded
                ? "Pronto para fechar"
                : "Mês em andamento: prévia"}
          </p>
        </div>
        <label className="flex flex-col gap-1 text-sm">
          <span className="text-muted-foreground">Mês</span>
          <Input
            type="month"
            value={month}
            onChange={(event) => event.target.value && setMonth(event.target.value)}
            className="w-full sm:w-44"
            aria-label="Mês do fechamento"
          />
        </label>
      </div>

      {report.isLoading ? (
        <p className="mt-6 text-sm text-muted-foreground">Carregando…</p>
      ) : report.isError || !data?.dre ? (
        <div className="mt-6 flex flex-col items-start gap-3">
          <p className="text-sm text-muted-foreground">Não foi possível carregar o fechamento.</p>
          <Button variant="outline" size="sm" onClick={() => report.refetch()}>
            Tentar novamente
          </Button>
        </div>
      ) : (
        <>
          <dl className="mt-5 divide-y divide-border/60">
            {dreRows(data).map((row) => (
              <div key={row.label} className="flex items-center justify-between gap-4 py-2 text-sm">
                <dt className={row.total ? "font-semibold" : "text-muted-foreground"}>
                  {row.label}
                </dt>
                <dd className={`tabular-nums ${row.total ? "font-semibold" : ""}`}>
                  {row.cents === null ? "sem referência" : centsToBRL(row.cents)}
                </dd>
              </div>
            ))}
          </dl>
          <p className="mt-3 text-xs text-muted-foreground">
            {data.counts.payments} pagamentos · impostos pela alíquota de referência · custo LSX por
            vidas
          </p>
          <div className="mt-5 grid gap-2 sm:flex sm:flex-wrap">
            <Button
              variant="outline"
              onClick={() =>
                download(
                  new Blob([buildMonthCloseCsv(data)], { type: "text/csv;charset=utf-8" }),
                  monthCloseFileName(data, "csv"),
                )
              }
            >
              <Download className="mr-2 h-4 w-4" /> Baixar planilha
            </Button>
            <Button
              variant="outline"
              onClick={async () =>
                download(await buildMonthClosePdf(data), monthCloseFileName(data, "pdf"))
              }
            >
              <FileText className="mr-2 h-4 w-4" /> Baixar PDF
            </Button>
            {data.closeEnabled && data.monthEnded ? (
              <Button onClick={() => freeze.mutate()} disabled={freeze.isPending}>
                <Lock className="mr-2 h-4 w-4" /> {data.closed ? "Fechar de novo" : "Fechar o mês"}
              </Button>
            ) : null}
          </div>
          {freeze.isError ? (
            <p className="mt-2 text-sm text-destructive">
              Não foi possível fechar o mês. Tente novamente.
            </p>
          ) : null}
        </>
      )}
    </GlassCard>
  );
}
