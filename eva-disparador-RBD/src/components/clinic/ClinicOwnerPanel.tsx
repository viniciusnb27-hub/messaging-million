import { Link } from "react-router-dom";
import { Button } from "@/components/ui/button";
import { GlassCard } from "@/components/eva";
import {
  consultationsPerLife,
  type ClinicUsage,
  type OwnerAction,
} from "@/lib/eva/clinic-owner-panel";

function Tile({ label, value, helper }: { label: string; value: string; helper?: string }) {
  return (
    <GlassCard className="p-4">
      <p className="text-xs text-muted-foreground">{label}</p>
      <p className="mt-2 text-2xl font-semibold">{value}</p>
      {helper ? <p className="mt-1 text-xs text-muted-foreground">{helper}</p> : null}
    </GlassCard>
  );
}

/** "Uso da clínica" no mês e "Precisa de você": a metade de baixo da gestão do dono. */
export function ClinicOwnerPanel({
  usage,
  usageError,
  actions,
  actionsReady,
}: {
  usage: ClinicUsage | null | undefined;
  usageError: boolean;
  actions: OwnerAction[];
  /** false enquanto a prontidão ainda não foi lida: não afirmar "nada pendente". */
  actionsReady: boolean;
}) {
  const perLife = usage ? consultationsPerLife(usage) : null;
  return (
    <>
      <section aria-labelledby="clinica-uso" className="space-y-3">
        <h2 id="clinica-uso" className="font-semibold">
          Uso da clínica neste mês
        </h2>
        {usageError ? (
          <p role="alert" className="text-sm text-destructive">
            Não foi possível carregar o uso da clínica. Atualize a página; só a Diretoria vê estes
            números.
          </p>
        ) : usage ? (
          <div className="grid gap-3 sm:grid-cols-2 lg:grid-cols-4">
            <Tile label="Consultas realizadas" value={String(usage.consultationsDone)} />
            <Tile
              label="Consultas por vida"
              value={perLife ?? "—"}
              helper={`${usage.activeLives} ${usage.activeLives === 1 ? "vida ativa" : "vidas ativas"}`}
            />
            <Tile label="Consultas grátis usadas" value={String(usage.freeUsed)} />
            <Tile
              label="Consultas grátis não usadas"
              value={String(usage.freeUnused)}
              helper={`de ${usage.freeGranted} concedidas no mês`}
            />
            <Tile label="Cancelamentos" value={String(usage.consultationsCanceled)} />
          </div>
        ) : (
          <p className="text-sm text-muted-foreground">Carregando o uso do mês…</p>
        )}
      </section>

      <section aria-labelledby="clinica-precisa" className="space-y-3">
        <h2 id="clinica-precisa" className="font-semibold">
          Precisa de você
        </h2>
        {!actionsReady ? (
          <p className="text-sm text-muted-foreground">Conferindo o que está pendente…</p>
        ) : actions.length ? (
          <ul className="space-y-2">
            {actions.map((action) => (
              <li
                key={action.id}
                className="flex flex-wrap items-center justify-between gap-3 rounded-xl border border-border/70 px-4 py-3"
              >
                <div className="min-w-0 flex-1">
                  <p
                    className={
                      action.tone === "danger"
                        ? "text-sm font-medium text-destructive"
                        : "text-sm font-medium"
                    }
                  >
                    {action.title}
                  </p>
                  <p className="mt-1 text-xs text-muted-foreground">{action.detail}</p>
                </div>
                <Button asChild variant="outline">
                  <Link to={action.href} aria-label={`Resolver: ${action.title}`}>
                    Resolver
                  </Link>
                </Button>
              </li>
            ))}
          </ul>
        ) : (
          <p className="text-sm text-muted-foreground">Nada esperando por você.</p>
        )}
      </section>
    </>
  );
}
