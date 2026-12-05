import { Check, X } from "lucide-react";
import type { ProposalStatus } from "@/lib/eva/vender/contract";
import { cn } from "@/lib/utils";

const STEPS = ["Rascunho", "Enviada", "Aceita", "Paga / confirmada"] as const;

/** Índice do passo atual (0 a 3). Vencida cai em "Enviada"; cancelada fica fora do caminho. */
function currentStep(status: ProposalStatus): number {
  if (status === "CONFIRMED") return 3;
  if (status === "ACCEPTED") return 2;
  if (status === "SENT" || status === "EXPIRED") return 1;
  return 0;
}

/**
 * Linha do tempo vertical da proposta. O estado nunca é só cor: passo feito leva check e
 * "(feito)", o atual leva a frase do próximo passo, vencida e cancelada levam X e texto.
 */
export function ProposalTimeline({
  status,
  nextStepText,
}: {
  status: ProposalStatus;
  nextStepText?: string;
}) {
  const current = currentStep(status);
  const closed = status === "CANCELLED" || status === "EXPIRED";
  return (
    <ol
      aria-label="Andamento da proposta"
      className="relative grid gap-4 border-l-2 border-eva-v-border pl-5"
    >
      {STEPS.map((label, index) => {
        const done = status === "CONFIRMED" ? index <= current : index < current;
        const active = index === current && !closed && status !== "CONFIRMED";
        return (
          <li key={label} aria-current={active ? "step" : undefined} className="relative">
            <span
              aria-hidden="true"
              className={cn(
                "absolute -left-[1.85rem] top-0.5 grid size-3 place-items-center rounded-full border-2 border-eva-v-border bg-eva-v-surface",
                done && "border-eva-v-action bg-eva-v-action text-eva-v-action-foreground",
                active && "border-eva-v-action",
              )}
            >
              {done ? <Check className="size-2" /> : null}
            </span>
            <p className={cn("text-sm font-semibold", !done && !active && "text-muted-foreground")}>
              {label}
              {done ? " (feito)" : ""}
            </p>
            {active && nextStepText ? (
              <p className="text-[13px] text-muted-foreground">{nextStepText}</p>
            ) : null}
          </li>
        );
      })}
      {closed ? (
        <li className="relative">
          <span
            aria-hidden="true"
            className="absolute -left-[1.85rem] top-0.5 grid size-3 place-items-center text-destructive"
          >
            <X className="size-3" />
          </span>
          <p className="text-sm font-semibold text-destructive">
            {status === "EXPIRED" ? "Vencida" : "Cancelada"}
          </p>
          {nextStepText ? (
            <p className="text-[13px] text-muted-foreground">{nextStepText}</p>
          ) : null}
        </li>
      ) : null}
    </ol>
  );
}
