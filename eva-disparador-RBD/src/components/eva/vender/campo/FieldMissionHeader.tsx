import { useState } from "react";
import { MapPin, Target } from "lucide-react";
import { StatusBadge } from "@/components/eva/primitives";
import { Button } from "@/components/ui/button";
import {
  AVISO_POSICAO,
  CARD_CLASS,
  SECONDARY_BTN,
  requestPosition,
} from "@/components/eva/vender/campo/helpers";
import type { FieldPosition } from "@/lib/eva/vender/campo-client";
import type { FieldMissionToday } from "@/lib/eva/vender/contract";
import { cn } from "@/lib/utils";

type Mission = NonNullable<FieldMissionToday["mission"]>;

/** Topo da tela: missão de hoje (cidade, equipe, meta × vendas) e o check-in "Estou em campo". */
export function FieldMissionHeader({
  mission,
  pending,
  error,
  onCheckin,
}: {
  mission: Mission;
  pending: boolean;
  error: string | null;
  onCheckin: (position: FieldPosition | null) => void;
}) {
  const [asking, setAsking] = useState(false);
  const [locating, setLocating] = useState(false);
  const goal = Math.max(mission.goalSales, 0);
  const percent = goal > 0 ? Math.min(100, Math.round((mission.salesToday / goal) * 100)) : 0;

  async function confirm(withPosition: boolean) {
    setLocating(withPosition);
    const position = withPosition ? await requestPosition() : null;
    setLocating(false);
    setAsking(false);
    onCheckin(position);
  }

  return (
    <section aria-label="Missão de hoje" className={cn("space-y-4", CARD_CLASS)}>
      <div className="flex items-start justify-between gap-3">
        <div className="min-w-0">
          <p className="text-xs font-semibold uppercase tracking-wider text-muted-foreground">
            Missão de hoje
          </p>
          <h2 className="mt-1 flex items-center gap-2 text-base font-semibold text-foreground">
            <MapPin className="size-5 shrink-0 text-eva-v-action" aria-hidden="true" />
            <span className="truncate">
              {mission.city} / {mission.state}
            </span>
          </h2>
          <p className="mt-1 text-sm text-muted-foreground">{mission.teamName}</p>
        </div>
        {mission.checkedIn ? <StatusBadge tone="success">Em campo</StatusBadge> : null}
      </div>

      <div>
        <div className="flex items-baseline justify-between text-sm">
          <span className="flex items-center gap-1.5 text-muted-foreground">
            <Target className="size-4" aria-hidden="true" />
            Meta do dia
          </span>
          <span className="font-semibold text-foreground">
            {mission.salesToday} de {goal} vendas
          </span>
        </div>
        <div
          role="progressbar"
          aria-label="Vendas de hoje em relação à meta"
          aria-valuemin={0}
          aria-valuemax={goal}
          aria-valuenow={Math.min(mission.salesToday, goal)}
          className="mt-2 h-2 overflow-hidden rounded-full bg-eva-v-surface-sunken"
        >
          <div className="h-full rounded-full bg-eva-v-action" style={{ width: `${percent}%` }} />
        </div>
      </div>

      {mission.checkedIn ? null : asking ? (
        <div className="space-y-3 rounded-[1.35rem] border border-eva-v-border bg-eva-v-surface-sunken p-3">
          <p className="text-sm text-foreground">{AVISO_POSICAO}</p>
          <div className="grid gap-2 sm:grid-cols-2">
            <Button
              className={cn(
                SECONDARY_BTN,
                "bg-eva-v-action text-eva-v-action-foreground hover:bg-eva-v-action/90",
              )}
              disabled={pending || locating}
              onClick={() => void confirm(true)}
            >
              {locating ? "Buscando posição…" : "Usar minha posição"}
            </Button>
            <Button
              variant="outline"
              className={SECONDARY_BTN}
              disabled={pending || locating}
              onClick={() => void confirm(false)}
            >
              Continuar sem posição
            </Button>
          </div>
        </div>
      ) : (
        <Button
          variant="outline"
          className={cn(SECONDARY_BTN, "w-full")}
          disabled={pending}
          onClick={() => setAsking(true)}
        >
          Estou em campo
        </Button>
      )}
      {error ? (
        <p role="alert" className="text-sm text-destructive">
          {error}
        </p>
      ) : null}
    </section>
  );
}
