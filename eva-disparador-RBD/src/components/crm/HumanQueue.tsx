import { Headset } from "lucide-react";
import { Button } from "@/components/ui/button";
import { EmptyState } from "@/components/eva";
import { TemperatureDot } from "@/components/crm/CrmBoard";
import type { QueueItem } from "@/lib/eva/funnel-phases";

/** Aba "Precisa de você": fila humana por prioridade, com o motivo e o que a Eva já fez. */
export function HumanQueue({
  items,
  onOpen,
}: {
  items: QueueItem[];
  onOpen: (leadId: string) => void;
}) {
  if (!items.length) {
    return (
      <EmptyState
        icon={Headset}
        title="Nada esperando por você"
        description="Quando a Eva precisar de uma pessoa para fechar ou resolver um caso, ele aparece aqui."
      />
    );
  }
  return (
    <ol className="space-y-2" data-testid="crm-fila-humana" aria-label="Precisa de você">
      {items.map(({ lead, profile }, index) => (
        <li
          key={lead.id}
          data-testid="crm-fila-item"
          className="flex flex-wrap items-center gap-3 rounded-lg border bg-card p-3"
        >
          <span className="grid h-8 w-8 shrink-0 place-items-center rounded-full bg-primary/10 text-sm font-semibold text-primary">
            {index + 1}
          </span>
          <div className="min-w-0 flex-1 basis-56">
            <p className="truncate text-sm font-semibold">{lead.contact_name}</p>
            <p className="text-xs text-muted-foreground">
              {profile.queueReason ?? "A Eva pede atendimento humano."}
            </p>
            {profile.nextAction ? (
              <p className="mt-0.5 text-xs">
                <span className="text-muted-foreground">Sugestão da Eva: </span>
                {profile.nextAction}
              </p>
            ) : null}
          </div>
          <TemperatureDot temperature={profile.temperature} />
          <Button size="sm" className="min-h-11 sm:min-h-9" onClick={() => onOpen(lead.id)}>
            Abrir
          </Button>
        </li>
      ))}
    </ol>
  );
}
