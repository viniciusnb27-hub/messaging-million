import { Activity } from "lucide-react";
import { GlassCard, StatusBadge } from "@/components/eva";
import {
  CHANNEL_KIND_LABEL,
  CHANNEL_STATUS_LABEL,
  channelReasonLabel,
  parseChannelHealth,
  worstChannelStatus,
  type ChannelStatus,
} from "@/lib/eva/channel-health";

export const CHANNEL_TONE: Record<ChannelStatus, "success" | "warning" | "danger"> = {
  ok: "success",
  atencao: "warning",
  caido: "danger",
};

function when(iso: string | null): string {
  if (!iso) return "sem evento";
  const d = new Date(iso);
  return Number.isNaN(d.getTime()) ? "sem evento" : d.toLocaleString("pt-BR");
}

/** Tela "Saúde dos canais": todos os canais da EVA com o último estado e o motivo. */
export function ChannelHealthSection({
  data,
  loading,
  failed,
}: {
  data: unknown;
  loading: boolean;
  failed: boolean;
}) {
  const health = data ? parseChannelHealth(data) : null;
  return (
    <GlassCard className="space-y-4 p-5" data-testid="channel-health">
      <h2 className="flex items-center gap-2 text-base font-semibold">
        <Activity className="h-4 w-4" />
        Saúde dos canais
      </h2>
      <p className="text-sm text-muted-foreground">
        Aparelhos WhatsApp, e-mail, webhooks, pedidos, filas e Edge Functions: último estado de cada
        canal e o motivo quando não está ok.
      </p>
      {loading ? <p className="text-sm text-muted-foreground">Lendo…</p> : null}
      {failed ? <p className="text-sm text-destructive">Sem leitura da Saúde dos canais.</p> : null}
      {health && !health.flagOn ? (
        <p className="text-sm text-muted-foreground">
          A checagem está desligada. Nenhum canal é lido até o dono ligar.
        </p>
      ) : null}
      {health && health.flagOn && health.rows.length === 0 ? (
        <p className="text-sm text-muted-foreground">Ainda sem leitura de canais.</p>
      ) : null}
      {health ? (
        <ul className="divide-y divide-border/60 text-sm">
          {health.rows.map((row) => (
            <li
              key={`${row.kind}:${row.ref}:${row.empresa ?? ""}`}
              className="flex flex-col gap-1 py-3 sm:flex-row sm:items-center sm:justify-between"
            >
              <div className="min-w-0">
                <div className="flex flex-wrap items-center gap-2">
                  <p className="font-medium">{row.label}</p>
                  <StatusBadge tone={CHANNEL_TONE[row.status]}>
                    {CHANNEL_STATUS_LABEL[row.status]}
                  </StatusBadge>
                </div>
                <p className="text-xs text-muted-foreground">
                  {CHANNEL_KIND_LABEL[row.kind]}
                  {row.empresa ? ` · ${row.empresa}` : ""}
                  {row.reason ? ` · ${channelReasonLabel(row.reason)}` : ""}
                </p>
              </div>
              <p className="shrink-0 text-xs text-muted-foreground">
                Último evento: {when(row.lastEventAt)}
              </p>
            </li>
          ))}
        </ul>
      ) : null}
    </GlassCard>
  );
}

/**
 * Card para a tela de Integrações (/admin/integracoes): resumo da Saúde dos canais.
 * Recebe o mesmo `data` de useChannelHealth.
 */
export function ChannelHealthCard({ data, loading }: { data: unknown; loading: boolean }) {
  const health = data ? parseChannelHealth(data) : null;
  const worst = health ? worstChannelStatus(health) : null;
  return (
    <GlassCard className="space-y-2 p-5" data-testid="channel-health-card">
      <div className="flex flex-wrap items-center gap-2">
        <h2 className="text-base font-semibold">Saúde dos canais</h2>
        {health && health.flagOn && worst ? (
          <StatusBadge tone={CHANNEL_TONE[worst]}>{CHANNEL_STATUS_LABEL[worst]}</StatusBadge>
        ) : (
          <StatusBadge tone="neutral">{loading ? "Lendo…" : "Desligado"}</StatusBadge>
        )}
      </div>
      <p className="text-sm text-muted-foreground">
        {health && health.flagOn
          ? `${health.summary.caido} caído(s) · ${health.summary.atencao} em atenção · ${health.summary.ok} ok`
          : "Aviso de canal caído desligado. O dono liga em Ajustes."}
      </p>
    </GlassCard>
  );
}
