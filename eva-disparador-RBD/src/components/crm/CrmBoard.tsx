import { memo, useState } from "react";
import {
  DndContext,
  DragOverlay,
  KeyboardSensor,
  MeasuringStrategy,
  PointerSensor,
  TouchSensor,
  defaultDropAnimationSideEffects,
  useDraggable,
  useDroppable,
  useSensor,
  useSensors,
  type DragEndEvent,
  type DragStartEvent,
  type DropAnimation,
} from "@dnd-kit/core";
import { CSS } from "@dnd-kit/utilities";
import { Bot, Clock, GripVertical, Headset, Lock, Sparkles, UserRound } from "lucide-react";
import { Button } from "@/components/ui/button";
import { Checkbox } from "@/components/ui/checkbox";
import { cn } from "@/lib/utils";
import { stageColorClasses, type Lead, type Stage } from "@/components/crm/types";
import { FUNNEL_LOCK_HINT, isLockedStage, type FunnelBlock } from "@/lib/eva/funil-mobimedical";
import {
  displayStageName,
  moneyBRL,
  moneyBRLShort,
  timeInStage,
  type StageTotal,
} from "@/lib/eva/crm-receita";
import {
  isOverdue,
  phaseInfo,
  type LeadProfile,
  type PhaseKey,
  type Temperature,
} from "@/lib/eva/funnel-phases";
import {
  realStatusDate,
  realStatusTone,
  type CrmRealStatus,
  type CrmRealStatusTone,
} from "@/lib/eva/crm-status-real";

export type BoardLead = {
  lead: Lead;
  responsible: string;
  isEva: boolean;
  product: string;
  since: string | undefined;
  /** Status real do cliente (public.eva_crm_status_real); sem sinal, sem selo. */
  realStatus?: CrmRealStatus | null;
  /** Funil inteligente (flag eva.crm_funnel_phases): nome da etapa e perfil vivo do lead. */
  stageName?: string;
  profile?: LeadProfile;
  /** Funil por papel (flag eva.crm_funil_por_papel): atalho "Mandar link de pagamento" no card. */
  linkButton?: boolean;
};

const TEMPERATURE_LABEL: Record<Temperature, string> = {
  quente: "Quente",
  morna: "Morna",
  fria: "Fria",
};
const TEMPERATURE_DOT: Record<Temperature, string> = {
  quente: "bg-destructive",
  morna: "bg-warning",
  fria: "bg-info",
};

/** Bolinha de temperatura: cor e texto (nunca só cor). */
export function TemperatureDot({ temperature }: { temperature: Temperature | null | undefined }) {
  if (!temperature) return null;
  return (
    <span
      data-testid="crm-temperatura"
      data-temperatura={temperature}
      title={`Temperatura: ${TEMPERATURE_LABEL[temperature]}`}
      className="inline-flex shrink-0 items-center gap-1 text-[11px] text-muted-foreground"
    >
      <span className={cn("h-2.5 w-2.5 rounded-full", TEMPERATURE_DOT[temperature])} />
      {TEMPERATURE_LABEL[temperature]}
    </span>
  );
}

const TONE_CLASS: Record<CrmRealStatusTone, string> = {
  success: "eva-tone-success",
  warning: "eva-tone-warning",
  danger: "eva-tone-danger",
  info: "eva-tone-info",
  muted: "eva-tone-neutral",
};

/** Selo do status real: o que o banco sabe do cliente e a data do último evento. */
export function RealStatusBadge({ status }: { status: CrmRealStatus }) {
  const date = realStatusDate(status.at);
  return (
    <span
      data-testid="crm-selo-status"
      data-status={status.key}
      title={date ? `${status.label} · último evento em ${date}` : status.label}
      className={cn(
        "inline-flex max-w-full items-center gap-1 truncate rounded-full border px-2 py-0.5 text-[11px] font-medium",
        TONE_CLASS[realStatusTone(status.key)],
      )}
    >
      <span className="truncate">{status.label}</span>
      {date ? <span className="opacity-75">· {date}</span> : null}
    </span>
  );
}

export type BoardGroup = {
  block: FunnelBlock | null;
  /** Fase do funil inteligente; quando existe, o grupo ganha a cor da fase. */
  phase?: PhaseKey | null;
  label: string;
  stages: Stage[];
};

/** Card enxuto do funil inteligente: etapa, temperatura, próxima ação da Eva, etiquetas e marca humana. */
function LeanProfile({ item }: { item: BoardLead }) {
  const profile = item.profile;
  if (!profile) return null;
  const overdue = isOverdue(profile);
  return (
    <div className="mt-2 space-y-1.5" data-testid="crm-card-enxuto">
      <div className="flex items-center justify-between gap-2">
        {item.stageName ? (
          <span className="truncate text-[11px] font-medium text-muted-foreground">
            {item.stageName}
          </span>
        ) : (
          <span />
        )}
        <TemperatureDot temperature={profile.temperature} />
      </div>
      {profile.nextAction ? (
        <p className="flex items-start gap-1.5 text-xs" data-testid="crm-proxima-acao">
          <Sparkles className="mt-0.5 h-3 w-3 shrink-0 text-primary" aria-hidden="true" />
          <span className="min-w-0 break-words">
            <span className="text-muted-foreground">Eva: </span>
            {profile.nextAction}
          </span>
        </p>
      ) : null}
      {profile.intent || profile.objection || overdue ? (
        <div className="flex flex-wrap gap-1" data-testid="crm-etiquetas">
          {profile.intent ? (
            <span className="rounded-full border eva-tone-info px-2 py-0.5 text-[11px]">
              {profile.intent}
            </span>
          ) : null}
          {profile.objection ? (
            <span className="rounded-full border eva-tone-warning px-2 py-0.5 text-[11px]">
              Objeção: {profile.objection}
            </span>
          ) : null}
          {overdue ? (
            <span className="inline-flex items-center gap-1 rounded-full border eva-tone-danger px-2 py-0.5 text-[11px]">
              <Clock className="h-3 w-3" aria-hidden="true" />
              Parado além do prazo
            </span>
          ) : null}
        </div>
      ) : null}
      {profile.humanAgent || profile.withSeller ? (
        <span
          className="inline-flex max-w-full items-center gap-1 rounded-md bg-primary/10 px-2 py-0.5 text-[11px] font-medium text-primary"
          data-testid="crm-marca-humano"
        >
          <Headset className="h-3 w-3 shrink-0" aria-hidden="true" />
          <span className="truncate">
            {profile.humanAgent ? `Atendimento humano: ${profile.humanAgent}` : "Com vendedor"}
          </span>
        </span>
      ) : null}
    </div>
  );
}

function LeadCardImpl({
  item,
  overlay = false,
  selected = false,
  highlighted = false,
  onToggleSelect,
  onClick,
}: {
  item: BoardLead;
  overlay?: boolean;
  selected?: boolean;
  highlighted?: boolean;
  onToggleSelect?: (leadId: string) => void;
  onClick?: () => void;
}) {
  const { lead } = item;
  const { attributes, listeners, setNodeRef, transform, isDragging } = useDraggable({
    id: lead.id,
    data: { type: "lead", lead },
  });
  const style = overlay
    ? { touchAction: "none" as const, willChange: "transform" as const }
    : {
        transform: CSS.Translate.toString(transform),
        touchAction: "none" as const,
        willChange: "transform" as const,
      };
  // Os botões do cartão não iniciam o arrastar; o corpo e a alça sim.
  const stopDragStart = (e: React.PointerEvent) => e.stopPropagation();
  const time = timeInStage(item.since);
  return (
    <div
      ref={setNodeRef}
      style={style}
      {...listeners}
      {...attributes}
      data-testid="crm-cartao"
      data-lead-id={lead.id}
      className={cn(
        "select-none rounded-md border bg-card p-3 shadow-sm transition-shadow hover:shadow-md",
        isDragging && "opacity-30",
        overlay && "rotate-2 shadow-xl",
        selected && "border-primary/60 bg-primary/5",
        highlighted && "animate-pulse ring-2 ring-primary/60",
      )}
    >
      <div className="flex items-start gap-2">
        {onToggleSelect ? (
          <span onPointerDown={stopDragStart} className="mt-0.5 inline-flex">
            <Checkbox
              checked={selected}
              onCheckedChange={() => onToggleSelect(lead.id)}
              aria-label={`Selecionar ${lead.contact_name}`}
            />
          </span>
        ) : null}
        <button
          type="button"
          className="min-w-0 flex-1 cursor-pointer text-left"
          onPointerDown={stopDragStart}
          onClick={onClick}
        >
          <span className="block truncate text-sm font-semibold">{lead.contact_name}</span>
          {item.product ? (
            <span className="mt-0.5 block truncate text-xs text-muted-foreground">
              {item.product}
            </span>
          ) : null}
          {item.realStatus ? (
            <span className="mt-1.5 flex">
              <RealStatusBadge status={item.realStatus} />
            </span>
          ) : null}
        </button>
        <span
          className="mt-0.5 cursor-grab text-muted-foreground active:cursor-grabbing"
          aria-label="Arrastar contato"
        >
          <GripVertical className="h-4 w-4" />
        </span>
      </div>
      {item.profile ? <LeanProfile item={item} /> : null}
      <button
        type="button"
        className="mt-3 flex w-full flex-wrap items-center gap-x-3 gap-y-1.5 text-left text-xs"
        onPointerDown={stopDragStart}
        onClick={onClick}
      >
        <span className={cn("font-semibold", lead.value === null && "text-muted-foreground")}>
          {lead.value === null ? "Sem valor" : moneyBRL.format(lead.value)}
        </span>
        {time ? (
          <span
            className="inline-flex items-center gap-1 text-muted-foreground"
            title="Tempo nesta etapa"
          >
            <Clock className="h-3 w-3" aria-hidden="true" />
            {time}
          </span>
        ) : null}
        <span
          className="ml-auto inline-flex max-w-full items-center gap-1 truncate text-muted-foreground"
          title="Responsável"
        >
          {item.isEva ? (
            <Bot className="h-3 w-3 text-primary" aria-hidden="true" />
          ) : (
            <UserRound className="h-3 w-3" aria-hidden="true" />
          )}
          <span className="truncate">{item.responsible}</span>
        </span>
      </button>
      {item.linkButton ? (
        <Button
          type="button"
          size="sm"
          variant="outline"
          className="mt-2 h-8 w-full"
          data-testid="crm-cartao-link-pagamento"
          onPointerDown={stopDragStart}
          onClick={onClick}
        >
          Mandar link de pagamento
        </Button>
      ) : null}
    </div>
  );
}

const LeadCard = memo(LeadCardImpl, (prev, next) => {
  if (prev.overlay !== next.overlay) return false;
  if (prev.selected !== next.selected) return false;
  if (prev.highlighted !== next.highlighted) return false;
  if (prev.onClick !== next.onClick) return false;
  if (prev.onToggleSelect !== next.onToggleSelect) return false;
  const a = prev.item;
  const b = next.item;
  return (
    a.responsible === b.responsible &&
    a.isEva === b.isEva &&
    a.product === b.product &&
    a.since === b.since &&
    a.stageName === b.stageName &&
    a.profile === b.profile &&
    a.linkButton === b.linkButton &&
    a.realStatus?.key === b.realStatus?.key &&
    a.realStatus?.at === b.realStatus?.at &&
    a.lead.id === b.lead.id &&
    a.lead.stage_id === b.lead.stage_id &&
    a.lead.position === b.lead.position &&
    a.lead.contact_name === b.lead.contact_name &&
    a.lead.value === b.lead.value &&
    a.lead.assigned_seller_id === b.lead.assigned_seller_id
  );
});

function StageColumn({
  stage,
  items,
  total,
  selectedIds,
  recentMoves,
  onToggleSelect,
  onLeadClick,
}: {
  stage: Stage;
  items: BoardLead[];
  total: StageTotal | undefined;
  selectedIds: ReadonlySet<string>;
  recentMoves: ReadonlySet<string>;
  onToggleSelect: (leadId: string) => void;
  onLeadClick: (lead: Lead) => void;
}) {
  const { setNodeRef, isOver } = useDroppable({ id: stage.id, data: { type: "stage", stage } });
  const locked = isLockedStage(stage);
  const count = total?.count ?? items.length;
  const value = total?.value ?? 0;
  return (
    <section
      ref={setNodeRef}
      data-testid={`crm-etapa-${stage.funnel_key ?? stage.id}`}
      className={cn(
        "flex w-[82vw] max-w-[320px] shrink-0 snap-center flex-col rounded-lg bg-muted/50 transition-colors sm:w-[300px] sm:snap-start",
        isOver && (locked ? "ring-2 ring-destructive/30" : "bg-primary/10 ring-2 ring-primary/30"),
      )}
    >
      <header className="border-b px-3 py-3">
        <div className="flex items-center gap-2">
          <span
            className={`h-2.5 w-2.5 rounded-full ${stageColorClasses[stage.color] ?? "bg-muted-foreground"}`}
          />
          <h2 className="flex-1 text-sm font-semibold">{displayStageName(stage.name)}</h2>
          {locked && (
            <span title={FUNNEL_LOCK_HINT} className="inline-flex">
              <Lock className="h-3.5 w-3.5 text-muted-foreground" aria-label={FUNNEL_LOCK_HINT} />
            </span>
          )}
        </div>
        <p className="mt-1 text-xs text-muted-foreground" data-testid="crm-totais-etapa">
          <span className="font-semibold text-foreground">{count}</span>{" "}
          {count === 1 ? "contato" : "contatos"} · {moneyBRLShort.format(value)}
        </p>
        {locked && (
          <p className="mt-1 text-[11px] text-muted-foreground" data-testid="crm-etapa-cadeado">
            {FUNNEL_LOCK_HINT}
          </p>
        )}
      </header>
      <div className="min-h-36 flex-1 space-y-2 p-2">
        {items.map((item) => (
          <LeadCard
            key={item.lead.id}
            item={item}
            selected={selectedIds.has(item.lead.id)}
            highlighted={recentMoves.has(item.lead.id)}
            onToggleSelect={onToggleSelect}
            onClick={() => onLeadClick(item.lead)}
          />
        ))}
        {items.length === 0 && (
          <div className="flex h-24 items-center justify-center rounded-md border border-dashed text-xs text-muted-foreground">
            {locked ? "Nenhum cliente nesta etapa" : "Solte um contato aqui"}
          </div>
        )}
      </div>
    </section>
  );
}

const dropAnimation: DropAnimation = {
  duration: 220,
  easing: "cubic-bezier(0.2, 0, 0, 1)",
  sideEffects: defaultDropAnimationSideEffects({
    styles: { active: { opacity: "0" } },
  }),
};

/** Quadro: as etapas em colunas (carrossel no celular), com arrastar e soltar. */
export function CrmBoard({
  groups,
  funnelMode,
  itemsByStage,
  totals,
  selectedIds,
  recentMoves,
  onToggleSelect,
  onLeadClick,
  onMove,
  onDraggingChange,
}: {
  groups: BoardGroup[];
  funnelMode: boolean;
  itemsByStage: ReadonlyMap<string, BoardLead[]>;
  totals: ReadonlyMap<string, StageTotal>;
  selectedIds: ReadonlySet<string>;
  recentMoves: ReadonlySet<string>;
  onToggleSelect: (leadId: string) => void;
  onLeadClick: (lead: Lead) => void;
  onMove: (leadId: string, stageId: string | null) => void;
  onDraggingChange: (dragging: boolean) => void;
}) {
  const [active, setActive] = useState<BoardLead | null>(null);
  const sensors = useSensors(
    useSensor(PointerSensor, { activationConstraint: { distance: 6 } }),
    useSensor(TouchSensor, { activationConstraint: { delay: 150, tolerance: 8 } }),
    useSensor(KeyboardSensor),
  );
  const find = (leadId: string) => {
    for (const items of itemsByStage.values()) {
      const found = items.find((item) => item.lead.id === leadId);
      if (found) return found;
    }
    return null;
  };
  const handleDragStart = ({ active: dragged }: DragStartEvent) => {
    onDraggingChange(true);
    setActive(find(String(dragged.id)));
  };
  const handleDragEnd = ({ active: dragged, over }: DragEndEvent) => {
    setActive(null);
    onDraggingChange(false);
    onMove(String(dragged.id), over ? String(over.id) : null);
  };
  const handleDragCancel = () => {
    setActive(null);
    onDraggingChange(false);
  };
  return (
    <DndContext
      sensors={sensors}
      onDragStart={handleDragStart}
      onDragEnd={handleDragEnd}
      onDragCancel={handleDragCancel}
      measuring={{ droppable: { strategy: MeasuringStrategy.Always } }}
    >
      <div
        className="flex flex-1 snap-x snap-mandatory gap-3 overflow-x-auto pb-4 sm:snap-proximity"
        style={{ touchAction: "pan-x", overscrollBehaviorX: "contain" }}
        data-testid={funnelMode ? "crm-funil-blocos" : "crm-quadro"}
      >
        {groups.map((group) => (
          <div
            key={group.phase ?? group.block ?? "todas"}
            className={funnelMode ? "flex shrink-0 flex-col gap-2" : "contents"}
            data-testid={
              group.phase
                ? `crm-fase-${group.phase}`
                : group.block
                  ? `crm-bloco-${group.block}`
                  : undefined
            }
          >
            {funnelMode && group.phase ? (
              <h3
                className={cn(
                  "flex items-center gap-2 rounded-md border px-3 py-1.5 text-xs font-semibold uppercase tracking-wide",
                  phaseInfo(group.phase).band,
                )}
              >
                <span className={cn("h-2 w-2 rounded-full", phaseInfo(group.phase).dot)} />
                {group.label}
              </h3>
            ) : funnelMode ? (
              <h3 className="px-1 text-xs font-semibold uppercase tracking-wide text-muted-foreground">
                {group.label}
              </h3>
            ) : null}
            <div className={funnelMode ? "flex flex-1 gap-3" : "contents"}>
              {group.stages.map((stage) => (
                <StageColumn
                  key={stage.id}
                  stage={stage}
                  items={itemsByStage.get(stage.id) ?? []}
                  total={totals.get(stage.id)}
                  selectedIds={selectedIds}
                  recentMoves={recentMoves}
                  onToggleSelect={onToggleSelect}
                  onLeadClick={onLeadClick}
                />
              ))}
            </div>
          </div>
        ))}
      </div>
      <DragOverlay dropAnimation={dropAnimation}>
        {active ? (
          <div className="w-[284px]">
            <LeadCard item={active} overlay />
          </div>
        ) : null}
      </DragOverlay>
    </DndContext>
  );
}
