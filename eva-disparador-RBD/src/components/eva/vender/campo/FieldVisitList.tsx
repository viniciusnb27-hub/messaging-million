import { Check, MessageCircle, Navigation, Phone } from "lucide-react";
import {
  CARD_CLASS,
  FOCUS_CLASS,
  SECONDARY_BTN,
  SELECTED_CLASS,
  VISIT_STATUS_ACTIONS,
  visitWindowLabel,
} from "@/components/eva/vender/campo/helpers";
import { EmptyState } from "@/components/eva/primitives";
import { Button } from "@/components/ui/button";
import { visitCallHref, visitRouteHref, visitWhatsappHref } from "@/lib/eva/vender/campo-client";
import { VISIT_STATUS_LABEL, type FieldVisit, type VisitStatus } from "@/lib/eva/vender/contract";
import { cn } from "@/lib/utils";

const linkClass =
  "inline-flex min-h-11 items-center justify-center gap-0 rounded-[0.9rem] border border-eva-v-border bg-eva-v-surface px-2 text-sm font-medium text-foreground sm:gap-2 hover:bg-eva-v-action-soft " +
  FOCUS_CLASS;

function VisitCard({
  visit,
  busy,
  onStatus,
}: {
  visit: FieldVisit;
  busy: boolean;
  onStatus: (visit: FieldVisit, status: VisitStatus) => void;
}) {
  const window = visitWindowLabel(visit.windowStart, visit.windowEnd);
  const call = visitCallHref(visit.contactNumber);
  const wa = visitWhatsappHref(visit.contactNumber);
  return (
    <li className={cn("space-y-3", CARD_CLASS)}>
      <div>
        <div className="flex items-start justify-between gap-2">
          <p className="text-[15px] font-semibold text-foreground">{visit.contactName}</p>
          <span className="shrink-0 text-xs font-medium text-muted-foreground">
            {VISIT_STATUS_LABEL[visit.status]}
          </span>
        </div>
        <p className="mt-1 text-sm text-muted-foreground">{visit.address}</p>
        {window ? <p className="mt-1 text-sm text-foreground">{window}</p> : null}
      </div>
      <div className="grid grid-cols-3 gap-2">
        <a
          className={linkClass}
          href={visitRouteHref(visit.address)}
          target="_blank"
          rel="noreferrer"
          aria-label={`Abrir rota até ${visit.contactName}`}
        >
          <Navigation className="size-4" aria-hidden="true" />
          <span className="max-sm:sr-only">Rota</span>
        </a>
        {call ? (
          <a className={linkClass} href={call} aria-label={`Ligar para ${visit.contactName}`}>
            <Phone className="size-4" aria-hidden="true" />
            <span className="max-sm:sr-only">Ligar</span>
          </a>
        ) : (
          <span
            className={cn(linkClass, "opacity-50")}
            aria-disabled="true"
            aria-label="Sem telefone para ligar"
          >
            <Phone className="size-4" aria-hidden="true" />
            <span className="max-sm:sr-only">Ligar</span>
          </span>
        )}
        {wa ? (
          <a
            className={linkClass}
            href={wa}
            target="_blank"
            rel="noreferrer"
            aria-label={`WhatsApp de ${visit.contactName}`}
          >
            <MessageCircle className="size-4" aria-hidden="true" />
            <span className="max-sm:sr-only">WhatsApp</span>
          </a>
        ) : (
          <span
            className={cn(linkClass, "opacity-50")}
            aria-disabled="true"
            aria-label="Sem WhatsApp disponível"
          >
            <MessageCircle className="size-4" aria-hidden="true" />
            <span className="max-sm:sr-only">WhatsApp</span>
          </span>
        )}
      </div>
      <div
        role="group"
        aria-label={`Status da visita a ${visit.contactName}`}
        className="grid grid-cols-2 gap-2"
      >
        {VISIT_STATUS_ACTIONS.map((status) => (
          <Button
            key={status}
            type="button"
            size="sm"
            className={cn(SECONDARY_BTN, visit.status === status && SELECTED_CLASS)}
            variant="outline"
            aria-pressed={visit.status === status}
            disabled={busy}
            onClick={() => onStatus(visit, status)}
          >
            {visit.status === status ? <Check className="mr-1 size-4" aria-hidden="true" /> : null}
            {VISIT_STATUS_LABEL[status]}
          </Button>
        ))}
      </div>
    </li>
  );
}

/** Lista "Visitas de hoje" com rota, ligação, WhatsApp e status em um toque. */
export function FieldVisitList({
  visits,
  busyVisitId,
  onStatus,
}: {
  visits: readonly FieldVisit[];
  busyVisitId: string | null;
  onStatus: (visit: FieldVisit, status: VisitStatus) => void;
}) {
  return (
    <section aria-labelledby="campo-visitas" className="space-y-3">
      <h2 id="campo-visitas" className="text-base font-semibold text-foreground">
        Visitas de hoje
      </h2>
      {visits.length === 0 ? (
        <EmptyState
          title="Nenhuma visita marcada para hoje"
          description="Use “Venda na porta” para atender quem você encontrar na rua."
        />
      ) : (
        <ul className="space-y-3">
          {visits.map((visit) => (
            <VisitCard
              key={visit.visitId}
              visit={visit}
              busy={busyVisitId === visit.visitId}
              onStatus={onStatus}
            />
          ))}
        </ul>
      )}
    </section>
  );
}
