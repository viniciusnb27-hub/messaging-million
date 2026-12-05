import { HandCoins } from "lucide-react";
import { GlassCard, MetricCard, StatusBadge } from "@/components/eva";
import { describeRevendaError, useRevendaShareStatement } from "@/lib/eva/revenda-client";
import { formatMoneyCents } from "@/lib/eva/v11/format";
import {
  LIVES_SOURCE_LABELS,
  SHARE_LINE_STATUS_LABELS,
  formatPeriodMonth,
  summarizeShareStatement,
} from "@/lib/eva/revenda-share-view";

/**
 * Month statement of the franchise 30% share: one line per confirmed receipt.
 * A preview until the frozen accrual exists; nothing is ever shown as available
 * while credit and payout stay paused.
 */
export function FranchiseShareStatementCard({
  empresaId,
  businessUnitId,
  periodMonth,
  sellerNames,
  showLines = true,
}: {
  empresaId?: string | null;
  businessUnitId?: string | null;
  periodMonth: string;
  sellerNames?: Map<string, string>;
  showLines?: boolean;
}) {
  const statement = useRevendaShareStatement(empresaId, businessUnitId, periodMonth);

  if (statement.isLoading) {
    return (
      <GlassCard className="p-5">
        <p className="text-sm text-muted-foreground" role="status">
          Carregando o extrato da participação…
        </p>
      </GlassCard>
    );
  }
  if (statement.isError || !statement.data) {
    return (
      <GlassCard className="space-y-3 p-5">
        <p className="text-sm text-muted-foreground" role="alert">
          {statement.error instanceof Error
            ? describeRevendaError(statement.error)
            : "Não foi possível carregar o extrato da participação."}
        </p>
        <button
          type="button"
          className="rounded-lg border border-border px-3 py-2 text-sm font-medium hover:bg-muted"
          onClick={() => void statement.refetch()}
        >
          Tentar novamente
        </button>
      </GlassCard>
    );
  }

  const data = statement.data;
  const summary = summarizeShareStatement(data);
  return (
    <div className="space-y-4">
      <section
        className="grid gap-4 md:grid-cols-3"
        aria-label={`Participação de ${formatPeriodMonth(data.periodMonth)}`}
      >
        <MetricCard
          label="Recebido no mês"
          value={formatMoneyCents(summary.receivedCents)}
          helper={`${summary.payments} pagamento(s) confirmado(s)`}
          icon={HandCoins}
          tone="info"
        />
        <MetricCard
          label="Participação do mês (prévia)"
          value={formatMoneyCents(summary.shareCents)}
          helper={summary.formula}
          icon={HandCoins}
          tone="success"
        />
        <MetricCard
          label="Disponível para repasse"
          value={formatMoneyCents(summary.availableCents)}
          helper="Repasse pausado até a conciliação da NF e do custo LSX"
          icon={HandCoins}
          tone="warning"
        />
      </section>
      {showLines ? (
        <GlassCard className="overflow-hidden p-0">
          <div className="flex flex-wrap items-center justify-between gap-3 border-b border-border/70 px-5 py-4 sm:px-6">
            <div>
              <h2 className="font-semibold">Extrato de {formatPeriodMonth(data.periodMonth)}</h2>
              <p className="mt-1 text-sm text-muted-foreground">
                Uma linha por pagamento recebido de cliente desta franquia.
              </p>
            </div>
            <StatusBadge tone="warning">Repasse pausado</StatusBadge>
          </div>
          {data.lines.length ? (
            <div className="divide-y divide-border/60">
              {data.lines.map((line) => (
                <div
                  key={line.paymentId}
                  className="grid gap-2 px-5 py-4 text-sm sm:grid-cols-[minmax(0,1.2fr)_repeat(4,minmax(0,0.7fr))_auto] sm:items-center sm:px-6"
                >
                  <div className="min-w-0">
                    <p className="truncate font-medium">
                      {line.contractNumber ?? "Contrato sem número"}
                    </p>
                    <p className="mt-1 text-xs text-muted-foreground">
                      {new Date(line.paidAt).toLocaleDateString("pt-BR")}
                      {line.sellerUserId && sellerNames?.get(line.sellerUserId)
                        ? ` · ${sellerNames.get(line.sellerUserId)}`
                        : ""}
                      {` · ${line.coveredLives ?? 0} vida(s) ${LIVES_SOURCE_LABELS[line.coveredLivesSource]}`}
                    </p>
                  </div>
                  <p>
                    <span className="text-xs text-muted-foreground sm:hidden">Recebido </span>
                    {formatMoneyCents(line.receivedCents)}
                  </p>
                  <p>
                    <span className="text-xs text-muted-foreground sm:hidden">Imposto </span>−{" "}
                    {formatMoneyCents(line.taxCents ?? 0)}
                  </p>
                  <p>
                    <span className="text-xs text-muted-foreground sm:hidden">LSX </span>−{" "}
                    {formatMoneyCents(line.lsxCents ?? 0)}
                  </p>
                  <p className="font-semibold">
                    <span className="text-xs font-normal text-muted-foreground sm:hidden">
                      30%{" "}
                    </span>
                    {line.shareCents == null ? "—" : formatMoneyCents(line.shareCents)}
                  </p>
                  <StatusBadge
                    tone={
                      line.status === "frozen"
                        ? "success"
                        : line.status === "preview"
                          ? "info"
                          : "warning"
                    }
                  >
                    {SHARE_LINE_STATUS_LABELS[line.status]}
                  </StatusBadge>
                </div>
              ))}
            </div>
          ) : (
            <p className="px-5 py-7 text-sm text-muted-foreground">
              Nenhum pagamento recebido neste mês.
            </p>
          )}
          {summary.linesWithoutShare ? (
            <p className="border-t border-border/70 px-5 py-3 text-xs text-warning sm:px-6">
              {summary.linesWithoutShare} pagamento(s) sem número de vidas ou sem referência
              aprovada ficaram fora da prévia. A gestão revisa esses casos.
            </p>
          ) : null}
        </GlassCard>
      ) : summary.linesWithoutShare ? (
        <p className="text-xs text-warning">
          {summary.linesWithoutShare} pagamento(s) sem número de vidas ou sem referência aprovada
          ficaram fora da prévia. A gestão revisa esses casos.
        </p>
      ) : null}
    </div>
  );
}
