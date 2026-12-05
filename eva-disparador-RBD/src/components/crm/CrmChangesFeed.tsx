import { useState } from "react";
import { ArrowRight, Bot, UserRound } from "lucide-react";
import { Button } from "@/components/ui/button";
import { displayStageName, timeInStage, type FunnelChange } from "@/lib/eva/crm-receita";

const COLLAPSED = 3;
const ago = (iso: string) => {
  const t = timeInStage(iso);
  return !t || t === "agora" ? "agora" : `há ${t}`;
};

/** Feed curto "o que mudou hoje": as trocas de etapa do dia, da mais nova para a mais antiga. */
export function CrmChangesFeed({
  total,
  items,
  onOpenLead,
}: {
  total: number;
  items: FunnelChange[];
  onOpenLead?: (leadId: string) => void;
}) {
  const [expanded, setExpanded] = useState(false);
  const shown = expanded ? items : items.slice(0, COLLAPSED);
  return (
    <section
      aria-label="O que mudou hoje"
      className="rounded-xl border bg-card p-3 sm:p-4"
      data-testid="crm-mudou-hoje"
    >
      <div className="flex items-center justify-between gap-2">
        <h2 className="text-sm font-semibold">O que mudou hoje</h2>
        <span className="text-xs text-muted-foreground">
          {total === 0 ? "Nada ainda" : `${total} ${total === 1 ? "mudança" : "mudanças"}`}
        </span>
      </div>
      {items.length === 0 ? (
        <p className="mt-2 text-sm text-muted-foreground">
          Quando um contato mudar de etapa, ele aparece aqui na hora.
        </p>
      ) : (
        <ul className="mt-2 divide-y">
          {shown.map((item, index) => (
            <li
              key={`${item.lead_id}-${item.em}-${index}`}
              className="flex flex-wrap items-center gap-x-2 gap-y-0.5 py-1.5 text-sm"
            >
              <button
                type="button"
                className="max-w-[12rem] truncate text-left font-medium hover:underline"
                onClick={() => onOpenLead?.(item.lead_id)}
              >
                {item.nome}
              </button>
              <span className="inline-flex items-center gap-1 text-xs text-muted-foreground">
                {item.de ? displayStageName(item.de) : "Novo"}
                <ArrowRight className="h-3 w-3" aria-hidden="true" />
                <span className="font-medium text-foreground">
                  {item.para ? displayStageName(item.para) : "—"}
                </span>
              </span>
              <span className="ml-auto inline-flex items-center gap-1 text-xs text-muted-foreground">
                {item.quem === "Eva" ? (
                  <Bot className="h-3 w-3 text-primary" aria-hidden="true" />
                ) : (
                  <UserRound className="h-3 w-3" aria-hidden="true" />
                )}
                {item.quem} · {ago(item.em)}
              </span>
            </li>
          ))}
        </ul>
      )}
      {items.length > COLLAPSED ? (
        <Button
          type="button"
          variant="ghost"
          size="sm"
          className="mt-1 h-7 px-2 text-xs"
          onClick={() => setExpanded((value) => !value)}
        >
          {expanded ? "Ver menos" : `Ver mais ${items.length - COLLAPSED}`}
        </Button>
      ) : null}
    </section>
  );
}
