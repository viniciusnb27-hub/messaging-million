import { QrCode } from "lucide-react";
import { Button } from "@/components/ui/button";
import { GlassCard, StatusBadge } from "@/components/eva/primitives";
import { formatChipPhone } from "@/lib/inboxPresentation";
import { CHIP_ACTION_LABELS, type ChipAction, type ChipView } from "@/lib/eva/chips-unified";

/**
 * Um chip na tela "Chips": nome, estado em português, papel decidido pela Eva, saúde e só as
 * ações que valem naquele estado. O cartão inteiro abre os detalhes; os botões não.
 */
export function ChipCard({
  view,
  busy,
  onOpen,
  onAction,
}: {
  view: ChipView;
  busy: boolean;
  onOpen: () => void;
  onAction: (action: ChipAction) => void;
}) {
  const phone = view.phone ? formatChipPhone(view.phone) : "Aguardando conexão";
  return (
    <GlassCard
      as="article"
      className="flex h-full min-w-0 flex-col gap-3 p-4 transition hover:border-primary/40"
    >
      <button
        type="button"
        onClick={onOpen}
        className="min-w-0 space-y-2 text-left"
        aria-label={`Detalhes de ${view.name}`}
      >
        <span className="flex items-start justify-between gap-2">
          <span className="min-w-0">
            <span className="block truncate text-base font-semibold">{view.name}</span>
            <span className="block truncate text-xs text-muted-foreground">{phone}</span>
          </span>
        </span>
        <span className="block">
          <StatusBadge tone={view.tone === "neutral" ? "neutral" : view.tone}>
            {view.stateLabel}
          </StatusBadge>
        </span>
        <span className="block text-sm text-muted-foreground">{view.role}</span>
        <span className="flex flex-wrap items-center gap-x-3 gap-y-1 text-xs text-muted-foreground">
          <span
            className={
              view.health.tone === "danger"
                ? "text-destructive"
                : view.health.tone === "warning"
                  ? "text-warning"
                  : ""
            }
          >
            Saúde: {view.health.label}
          </span>
          {view.usage ? <span>{view.usage}</span> : null}
        </span>
        {view.note ? <span className="block text-xs text-warning">{view.note}</span> : null}
      </button>
      {view.actions.length > 0 ? (
        <div className="mt-auto flex flex-wrap gap-2">
          {view.actions.map((action, index) => (
            <Button
              key={action}
              size="sm"
              variant={index === 0 && action !== "retire" ? "default" : "outline"}
              className="min-h-10 flex-1 sm:flex-none"
              disabled={busy}
              onClick={() => onAction(action)}
            >
              {action === "reconnect" ? <QrCode className="mr-2 h-4 w-4" /> : null}
              {CHIP_ACTION_LABELS[action]}
            </Button>
          ))}
        </div>
      ) : null}
    </GlassCard>
  );
}
