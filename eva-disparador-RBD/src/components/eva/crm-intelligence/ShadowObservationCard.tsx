import { GlassCard, StatusBadge } from "@/components/eva";
import type { EvaShadowObservation } from "@/hooks/useEvaCrmIntelligence";

function date(value?: string | null) {
  if (!value) return "sem dado de atualização";
  const parsed = new Date(value);
  return Number.isNaN(parsed.getTime()) ? value : parsed.toLocaleString("pt-BR");
}

function tone(status: EvaShadowObservation["status"]) {
  if (status === "AVAILABLE") return "success";
  if (status === "UNAVAILABLE") return "warning";
  return "neutral";
}

export function ShadowObservationCard({
  label,
  observation,
}: {
  label: string;
  observation?: EvaShadowObservation;
}) {
  if (!observation) {
    return (
      <GlassCard className="p-4">
        <p className="text-sm font-medium">{label}</p>
        <p className="mt-2 text-sm text-muted-foreground">
          Indisponível: a fonte não retornou uma observação para esta consulta.
        </p>
      </GlassCard>
    );
  }

  return (
    <GlassCard className="p-4">
      <div className="flex flex-wrap items-center justify-between gap-2">
        <p className="text-sm font-medium">{label}</p>
        <StatusBadge tone={tone(observation.status)}>{observation.status}</StatusBadge>
      </div>
      <dl className="mt-3 space-y-1 text-xs text-muted-foreground">
        <div className="flex justify-between gap-3">
          <dt>Fonte</dt>
          <dd>{observation.source}</dd>
        </div>
        <div className="flex justify-between gap-3">
          <dt>Atualização</dt>
          <dd>{date(observation.freshnessAt)}</dd>
        </div>
      </dl>
      {observation.status !== "AVAILABLE" ? (
        <p className="mt-3 text-sm text-muted-foreground">
          {observation.unavailableReason ?? "Sem observação suficiente para inferir uma métrica."}
        </p>
      ) : null}
    </GlassCard>
  );
}
