import { Link } from "react-router-dom";
import { Radar } from "lucide-react";
import { GlassCard, StatusBadge } from "@/components/eva";
import { composeTorre, type TorreStatus } from "@/lib/eva/torre-controle";

export const TORRE_LABEL: Record<TorreStatus, string> = {
  funciona: "Funciona",
  atencao: "Atenção",
  quebrado: "Quebrado",
  sem_dado: "Sem dado",
};
export const TORRE_TONE = {
  funciona: "success",
  atencao: "warning",
  quebrado: "danger",
  sem_dado: "neutral",
} as const;

/** Lista dos elos do negócio, cada um com estado honesto e o atalho que destrava. */
export function TorreControleSection({
  data,
  loading,
  failed,
}: {
  data: unknown;
  loading: boolean;
  failed: boolean;
}) {
  const elos = data ? composeTorre(data) : [];
  return (
    <GlassCard className="space-y-4 p-5" data-testid="torre-controle">
      <h2 className="flex items-center gap-2 text-base font-semibold">
        <Radar className="h-4 w-4" />
        Torre de controle
      </h2>
      <p className="text-sm text-muted-foreground">
        Cada elo do negócio com o estado real: funciona, atenção, quebrado ou sem dado.
      </p>
      {loading ? <p className="text-sm text-muted-foreground">Lendo…</p> : null}
      {failed ? (
        <p className="text-sm text-destructive">Sem leitura da Torre de controle.</p>
      ) : null}
      <ul className="divide-y divide-border/60 text-sm">
        {elos.map((elo) => (
          <li
            key={elo.key}
            className="flex flex-col gap-2 py-3 sm:flex-row sm:items-center sm:justify-between"
          >
            <div className="min-w-0">
              <div className="flex flex-wrap items-center gap-2">
                <p className="font-medium">{elo.label}</p>
                <StatusBadge tone={TORRE_TONE[elo.status]}>{TORRE_LABEL[elo.status]}</StatusBadge>
              </div>
              <p>{elo.headline}</p>
              {elo.detail ? <p className="text-xs text-muted-foreground">{elo.detail}</p> : null}
            </div>
            {elo.href ? (
              <Link to={elo.href} className="shrink-0 text-sm font-medium underline">
                {elo.action ?? "Abrir"}
              </Link>
            ) : null}
          </li>
        ))}
      </ul>
    </GlassCard>
  );
}
