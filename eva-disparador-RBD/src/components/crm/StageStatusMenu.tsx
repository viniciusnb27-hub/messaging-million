import { Check, ChevronDown, Lock } from "lucide-react";
import { Button } from "@/components/ui/button";
import {
  DropdownMenu,
  DropdownMenuContent,
  DropdownMenuItem,
  DropdownMenuLabel,
  DropdownMenuSeparator,
  DropdownMenuTrigger,
} from "@/components/ui/dropdown-menu";
import { cn } from "@/lib/utils";
import type { Stage } from "@/components/crm/types";
import { FUNNEL_BLOCKS, isLockedStage } from "@/lib/eva/funil-mobimedical";
import { displayStageName, stageTone } from "@/lib/eva/crm-receita";

/**
 * O único selo de status da linha. Clicar abre a troca de etapa: a mesma regra de soltar o
 * cartão no quadro (etapas do pagamento ficam travadas; cortesia e cancelamento pedem motivo).
 */
export function StageStatusMenu({
  leadName,
  current,
  label,
  stages,
  onChange,
}: {
  leadName: string;
  current: Stage | undefined;
  /** Texto do selo; vem da etapa do funil ou do status do cliente. */
  label: string;
  stages: Stage[];
  onChange: (stage: Stage) => void;
}) {
  const blocks = FUNNEL_BLOCKS.map(({ block, label: blockLabel }) => ({
    key: block as string,
    label: blockLabel,
    stages: stages.filter((stage) => stage.funnel_block === block),
  })).filter((group) => group.stages.length > 0);
  const loose = stages.filter(
    (stage) => !FUNNEL_BLOCKS.some(({ block }) => block === stage.funnel_block),
  );
  if (loose.length) blocks.push({ key: "outras", label: "Etapas", stages: loose });
  return (
    <DropdownMenu>
      <DropdownMenuTrigger asChild>
        <Button
          type="button"
          variant="outline"
          size="sm"
          className={cn(
            "h-7 gap-1 rounded-full px-2.5 text-xs font-semibold",
            `eva-tone-${stageTone(current)}`,
          )}
          aria-label={`Mudar a etapa de ${leadName}`}
          data-testid="crm-status-selo"
        >
          {label}
          <ChevronDown className="h-3 w-3 opacity-70" aria-hidden="true" />
        </Button>
      </DropdownMenuTrigger>
      <DropdownMenuContent align="start" className="max-h-80 w-64 overflow-y-auto">
        {blocks.map((group, index) => (
          <div key={group.key}>
            {index > 0 ? <DropdownMenuSeparator /> : null}
            <DropdownMenuLabel className="text-[11px] uppercase tracking-wide text-muted-foreground">
              {group.label}
            </DropdownMenuLabel>
            {group.stages.map((stage) => (
              <DropdownMenuItem
                key={stage.id}
                onSelect={() => onChange(stage)}
                className="justify-between"
              >
                <span>{displayStageName(stage.name)}</span>
                {stage.id === current?.id ? (
                  <Check className="h-3.5 w-3.5" aria-label="Etapa atual" />
                ) : isLockedStage(stage) ? (
                  <Lock
                    className="h-3.5 w-3.5 text-muted-foreground"
                    aria-label="Muda sozinha pelo pagamento"
                  />
                ) : null}
              </DropdownMenuItem>
            ))}
          </div>
        ))}
      </DropdownMenuContent>
    </DropdownMenu>
  );
}
