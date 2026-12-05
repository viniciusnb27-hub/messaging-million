import { useState, type ReactNode } from "react";
import { ChevronDown, CircleCheck, Clock3 } from "lucide-react";
import { EmptyState } from "@/components/eva";
import { LeadCard } from "@/components/eva/vender/LeadCard";
import { TODAY_QUEUE_LABEL } from "@/lib/eva/vender/today-queues";
import type { LeadCardModel, TodayQueueKey } from "@/lib/eva/vender/contract";

const QUEUE_HELP: Record<TodayQueueKey, string> = {
  transferred: "A IA conversou e passou o cliente para você. Responda primeiro.",
  due: "Retornos vencidos ou marcados para hoje. As atrasadas ficam no topo.",
  postsale: "Clientes que já compraram e precisam de uma pessoa.",
  cooling: "Contatos sem próxima ação. Marque uma data ou fale agora.",
};

const QUEUE_EMPTY: Record<TodayQueueKey, string> = {
  transferred: "Nenhum contato novo esperando você.",
  due: "Nada vencido nem marcado para hoje.",
  postsale: "Nenhum cliente precisando de atenção.",
  cooling: "Nenhum contato sem próxima ação.",
};

export type TodayQueueProps = {
  queue: TodayQueueKey;
  cards: readonly LeadCardModel[];
  defaultOpen?: boolean;
  onOpen: (card: LeadCardModel) => void;
  onReschedule?: (card: LeadCardModel) => void;
  renderMenu?: (card: LeadCardModel) => ReactNode;
};

/** Uma das 4 filas do Hoje. Com itens abre; vazia recolhe numa linha de 44 px (DESIGN-V2 §3.4). */
export function TodayQueue({
  queue,
  cards,
  defaultOpen = true,
  onOpen,
  onReschedule,
  renderMenu,
}: TodayQueueProps) {
  const empty = cards.length === 0;
  const [open, setOpen] = useState(defaultOpen && !empty);
  const panelId = `today-queue-${queue}`;
  const overdueCount = cards.filter(
    (card) => card.dueAt !== null && new Date(card.dueAt).getTime() < Date.now(),
  ).length;

  return (
    <section
      aria-labelledby={`${panelId}-title`}
      className="mx-auto w-full max-w-[880px] space-y-3"
    >
      <h2 id={`${panelId}-title`} className="font-semibold text-foreground">
        <button
          type="button"
          className={`flex min-h-11 w-full items-center gap-3 rounded-[0.9rem] text-left focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-eva-v-action focus-visible:ring-offset-2 focus-visible:ring-offset-eva-v-surface ${empty ? "text-sm font-medium" : "text-base"}`}
          aria-expanded={open}
          aria-controls={panelId}
          onClick={() => setOpen((value) => !value)}
        >
          {empty ? (
            <CircleCheck aria-hidden="true" className="size-5 shrink-0 text-success" />
          ) : (
            <ChevronDown
              aria-hidden="true"
              className={`h-4 w-4 shrink-0 text-muted-foreground transition-transform motion-reduce:transition-none ${open ? "" : "-rotate-90"}`}
            />
          )}
          {TODAY_QUEUE_LABEL[queue]}
          {empty ? (
            <span className="font-normal text-muted-foreground">Nada pendente</span>
          ) : (
            <span className="inline-flex min-w-6 items-center justify-center rounded-full bg-eva-v-action-soft px-2 py-0.5 text-sm font-medium tabular-nums text-foreground">
              {cards.length}
            </span>
          )}
          {overdueCount > 0 ? (
            <span className="eva-tone-warning inline-flex items-center gap-1 rounded-full border px-2.5 py-0.5 text-xs font-medium">
              <Clock3 className="size-3.5" aria-hidden="true" />
              {overdueCount} {overdueCount === 1 ? "atrasada" : "atrasadas"}
            </span>
          ) : null}
        </button>
      </h2>
      <div id={panelId} hidden={!open} className="space-y-2">
        {empty ? (
          <EmptyState
            icon={CircleCheck}
            title={TODAY_QUEUE_LABEL[queue]}
            description={QUEUE_EMPTY[queue]}
          />
        ) : (
          <>
            <p className="text-sm text-muted-foreground">{QUEUE_HELP[queue]}</p>
            <div className="grid gap-2">
              {cards.map((card, index) => (
                <LeadCard
                  key={`${card.queue}-${card.leadId}`}
                  card={card}
                  emphasis={queue === "transferred" && index === 0}
                  primaryCard={index === 0}
                  onOpen={onOpen}
                  onReschedule={onReschedule}
                  menu={renderMenu?.(card)}
                />
              ))}
            </div>
          </>
        )}
      </div>
    </section>
  );
}
