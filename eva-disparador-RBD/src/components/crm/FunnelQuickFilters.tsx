import { Flame, Hourglass, Tag, X } from "lucide-react";
import { Button } from "@/components/ui/button";
import { cn } from "@/lib/utils";
import {
  countQuickFilters,
  EMPTY_QUICK_FILTERS,
  FUNNEL_PHASES,
  type PhaseKey,
  type QuickFilters,
} from "@/lib/eva/funnel-phases";

type ChipProps = {
  active: boolean;
  onClick: () => void;
  icon: React.ReactNode;
  children: React.ReactNode;
  testId: string;
};

function Chip({ active, onClick, icon, children, testId }: ChipProps) {
  return (
    <Button
      type="button"
      size="sm"
      variant={active ? "default" : "outline"}
      aria-pressed={active}
      data-testid={testId}
      onClick={onClick}
      className="h-9 rounded-full"
    >
      {icon}
      {children}
    </Button>
  );
}

/** Filtros rápidos do funil: só quentes, parados além do prazo, objeção de preço e fase. */
export function FunnelQuickFilters({
  value,
  onChange,
}: {
  value: QuickFilters;
  onChange: (next: QuickFilters) => void;
}) {
  const set = (patch: Partial<QuickFilters>) => onChange({ ...value, ...patch });
  const active = countQuickFilters(value);
  return (
    <div className="flex flex-wrap items-center gap-2" data-testid="crm-filtros-rapidos">
      <Chip
        testId="filtro-quentes"
        active={value.hotOnly}
        onClick={() => set({ hotOnly: !value.hotOnly })}
        icon={<Flame className="mr-1.5 h-4 w-4" aria-hidden="true" />}
      >
        Só quentes
      </Chip>
      <Chip
        testId="filtro-parados"
        active={value.overdueOnly}
        onClick={() => set({ overdueOnly: !value.overdueOnly })}
        icon={<Hourglass className="mr-1.5 h-4 w-4" aria-hidden="true" />}
      >
        Parados além do prazo
      </Chip>
      <Chip
        testId="filtro-preco"
        active={value.priceObjection}
        onClick={() => set({ priceObjection: !value.priceObjection })}
        icon={<Tag className="mr-1.5 h-4 w-4" aria-hidden="true" />}
      >
        Objeção de preço
      </Chip>
      <span className="mx-1 hidden h-5 w-px bg-border sm:inline-block" aria-hidden="true" />
      {FUNNEL_PHASES.map((phase) => (
        <button
          key={phase.key}
          type="button"
          aria-pressed={value.phase === phase.key}
          data-testid={`filtro-fase-${phase.key}`}
          onClick={() => set({ phase: value.phase === phase.key ? null : (phase.key as PhaseKey) })}
          className={cn(
            "inline-flex h-9 items-center gap-1.5 rounded-full border px-3 text-sm font-medium transition-colors",
            value.phase === phase.key ? phase.band : "text-muted-foreground hover:bg-accent",
          )}
        >
          <span className={cn("h-2 w-2 rounded-full", phase.dot)} />
          {phase.label}
        </button>
      ))}
      {active > 0 ? (
        <Button
          type="button"
          size="sm"
          variant="ghost"
          className="h-9"
          onClick={() => onChange(EMPTY_QUICK_FILTERS)}
        >
          <X className="mr-1 h-4 w-4" aria-hidden="true" />
          Limpar filtros
        </Button>
      ) : null}
    </div>
  );
}
