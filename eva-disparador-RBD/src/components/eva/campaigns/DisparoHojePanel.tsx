import { useQuery } from "@tanstack/react-query";
import { AlertTriangle } from "lucide-react";
import { Progress } from "@/components/ui/progress";
import { GlassCard, StatusBadge } from "@/components/eva";
import {
  alertMessage,
  chipsSummary,
  disparoHojeQueryKey,
  fetchDisparoHoje,
  formatCents,
  percentOf,
  type DisparoHoje,
} from "@/lib/eva/campaigns/disparo-hoje";
import { formatCount } from "@/lib/eva/campaigns/campaign-home";

const timeOf = (iso: string) =>
  iso
    ? new Date(iso).toLocaleTimeString("pt-BR", {
        timeZone: "America/Sao_Paulo",
        hour: "2-digit",
        minute: "2-digit",
      })
    : "";

function Tile({
  label,
  value,
  note,
  testId,
}: {
  label: string;
  value: string;
  note?: string;
  testId?: string;
}) {
  return (
    <div className="min-w-0 rounded-lg border border-border/40 px-3 py-2.5" data-testid={testId}>
      <dt className="truncate text-[11px] text-muted-foreground">{label}</dt>
      <dd className="mt-0.5 text-lg font-semibold leading-tight tabular-nums">{value}</dd>
      {note ? <p className="mt-0.5 truncate text-[11px] text-muted-foreground">{note}</p> : null}
    </div>
  );
}

export function DisparoHojeView({ data }: { data: DisparoHoje }) {
  const progress = percentOf(data.sent, data.goal);
  const replyRate = data.sent > 0 ? Math.round((data.replies * 100) / data.sent) : 0;
  const chipTone =
    data.chips.blocked > 0
      ? "danger"
      : data.chips.paused > 0 || data.chips.offline > 0
        ? "warning"
        : "success";
  return (
    <div data-testid="disparo-hoje">
      <GlassCard className="space-y-4 p-4 sm:p-5">
        <div className="flex items-baseline justify-between gap-3">
          <h2 className="font-semibold">Hoje</h2>
          <span className="text-[11px] text-muted-foreground">
            {data.generatedAt ? `atualizado às ${timeOf(data.generatedAt)}` : ""}
          </span>
        </div>

        {data.alerts.length > 0 ? (
          <ul className="space-y-2" data-testid="disparo-hoje-alertas">
            {data.alerts.map((alert) => (
              <li
                key={alert.code}
                role="alert"
                className={
                  alert.level === "alert"
                    ? "flex gap-2 rounded-lg border border-destructive/40 bg-destructive/10 p-3 text-sm"
                    : "flex gap-2 rounded-lg border border-warning/40 bg-warning/10 p-3 text-sm"
                }
              >
                <AlertTriangle className="mt-0.5 h-4 w-4 shrink-0" aria-hidden />
                <span>{alertMessage(alert)}</span>
              </li>
            ))}
          </ul>
        ) : null}

        <div className="space-y-1.5">
          <div className="flex items-baseline justify-between gap-3">
            <p className="text-2xl font-semibold tabular-nums" data-testid="disparo-hoje-enviados">
              {formatCount(data.sent)}
              <span className="ml-1.5 text-sm font-normal text-muted-foreground">
                {data.goal > 0 ? `de ${formatCount(data.goal)} disparos` : "disparos enviados"}
              </span>
            </p>
            {data.goal > 0 ? (
              <span className="text-sm font-medium tabular-nums">{progress}%</span>
            ) : null}
          </div>
          {data.goal > 0 ? (
            <Progress
              value={progress}
              className="h-2"
              aria-label="Disparos de hoje em relação à meta do dia"
            />
          ) : (
            <p className="text-xs text-muted-foreground">
              Sem meta hoje: nenhum número ativo para disparo.
            </p>
          )}
        </div>

        <dl className="grid grid-cols-2 gap-2 sm:grid-cols-4">
          <Tile
            label="Respostas"
            value={formatCount(data.replies)}
            note={data.sent > 0 ? `${replyRate}% dos envios` : undefined}
          />
          <Tile
            label="Eva conversando"
            value={formatCount(data.conversations.active)}
            note={`${formatCount(data.conversations.evaMessages)} mensagens hoje`}
          />
          <Tile
            label="Propostas"
            value={formatCount(data.proposals.sent)}
            note={`${formatCount(data.proposals.accepted)} aceitas`}
          />
          <Tile
            label="Vendas pagas"
            value={formatCount(data.payments.count)}
            note={formatCents(data.payments.cents)}
          />
          <Tile
            label="Pediram para sair"
            value={formatCount(data.optOuts.count)}
            note={
              data.sent > 0 ? `${data.optOuts.pct.toLocaleString("pt-BR")}% dos envios` : undefined
            }
          />
          <Tile
            label="Custo de IA"
            value={formatCents(data.aiCost.cents)}
            note={
              data.aiCost.capCents
                ? `teto ${formatCents(data.aiCost.capCents)}`
                : "sem teto definido"
            }
          />
          <div
            className="col-span-2 min-w-0 rounded-lg border border-border/40 px-3 py-2.5"
            data-testid="disparo-hoje-chips"
          >
            <dt className="flex items-center justify-between gap-2 text-[11px] text-muted-foreground">
              Números de envio
              <StatusBadge tone={chipTone}>
                {data.chips.blocked > 0
                  ? "Atenção"
                  : data.chips.paused || data.chips.offline
                    ? "Parcial"
                    : "Saudáveis"}
              </StatusBadge>
            </dt>
            <dd className="mt-0.5 text-sm font-medium">{chipsSummary(data.chips)}</dd>
          </div>
        </dl>
      </GlassCard>
    </div>
  );
}

/** Painel "Hoje" ao vivo: uma só consulta (eva_disparo_hoje), renovada a cada 30 s. */
export function DisparoHojePanel({ empresaId }: { empresaId: string }) {
  const query = useQuery({
    queryKey: disparoHojeQueryKey(empresaId),
    queryFn: () => fetchDisparoHoje(empresaId),
    refetchInterval: 30_000,
    refetchIntervalInBackground: false,
  });
  if (query.isLoading) {
    return (
      <div
        className="h-40 animate-pulse rounded-xl bg-muted/40"
        aria-label="Carregando painel de hoje"
      />
    );
  }
  if (query.error || !query.data) {
    return (
      <div data-testid="disparo-hoje-erro">
        <GlassCard className="p-4 text-sm text-muted-foreground">
          O painel de hoje não carregou agora (isso não significa zero).{" "}
          <button type="button" className="underline" onClick={() => void query.refetch()}>
            Tentar de novo
          </button>
        </GlassCard>
      </div>
    );
  }
  return <DisparoHojeView data={query.data} />;
}
