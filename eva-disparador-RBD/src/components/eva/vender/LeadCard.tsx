import { useRef, useState, type ReactNode, type TouchEvent } from "react";
import { Link } from "react-router-dom";
import {
  Banknote,
  Clock3,
  FileText,
  MessageCircleMore,
  MoreHorizontal,
  Phone,
  Search,
} from "lucide-react";
import { Button } from "@/components/ui/button";
import { cn } from "@/lib/utils";
import { formatPhoneBr } from "@/lib/eva/vender/masks";
import { formatDue } from "@/lib/eva/vender/today-queues";
import {
  VENDER_PRODUCT_LABEL,
  venderLeadHref,
  type CockpitTab,
  type LeadCardModel,
  type LeadCardPrimaryAction,
  type VenderProductCode,
} from "@/lib/eva/vender/contract";

const PRIMARY: Record<
  LeadCardPrimaryAction,
  { label: string; tab: CockpitTab; icon: typeof Phone }
> = {
  reply: { label: "Responder", tab: "conversa", icon: MessageCircleMore },
  send_proposal: { label: "Enviar proposta", tab: "venda", icon: FileText },
  collect: { label: "Ver cobrança", tab: "venda", icon: Banknote },
  call: { label: "Ligar", tab: "conversa", icon: Phone },
  open: { label: "Abrir", tab: "conversa", icon: Search },
};

const PRODUCT_RING: Record<VenderProductCode, string> = {
  MOBIMEDICAL: "ring-eva-v-product-mobimedical",
  MOBIPEDIDOS: "ring-eva-v-product-mobipedidos",
  FREEMOBI: "ring-eva-v-product-freemobi",
};

/** Até duas iniciais do nome, para o avatar. */
function initialsOf(name: string): string {
  const parts = name.trim().split(/\s+/).filter(Boolean);
  const first = parts[0]?.[0] ?? "?";
  const last = parts.length > 1 ? (parts[parts.length - 1]?.[0] ?? "") : "";
  return `${first}${last}`.toUpperCase();
}

const SWIPE_MIN_PX = 90;

/** Só números, para o link de ligação. */
function telHref(number: string | null): string | null {
  const digits = (number ?? "").replace(/\D/g, "");
  if (digits.length < 8) return null;
  return `tel:+${digits.length <= 11 ? `55${digits}` : digits}`;
}

export type LeadCardProps = {
  card: LeadCardModel;
  /** Clicou para abrir o lead (ou na ação primária): registra o pin. */
  onOpen: (card: LeadCardModel) => void;
  /** Deslizar para a esquerda (celular) ou botão "Reagendar" do menu. */
  onReschedule?: (card: LeadCardModel) => void;
  /** Conteúdo do menu "…" (diálogos de etapa, valor e linha do tempo etc.). */
  menu?: ReactNode;
  /** Cor cheia na ação primária: só o primeiro cartão da fila "transferred". */
  emphasis?: boolean;
  /** Primeiro cartão da fila: ganha a superfície suave da Eva. */
  primaryCard?: boolean;
  now?: Date;
};

/** Cartão de lead do Hoje: uma ação primária e o resto no menu "…". */
export function LeadCard({
  card,
  onOpen,
  onReschedule,
  menu,
  emphasis = false,
  primaryCard = false,
  now,
}: LeadCardProps) {
  const [menuOpen, setMenuOpen] = useState(false);
  const touchStart = useRef<{ x: number; y: number } | null>(null);
  const primary = PRIMARY[card.primaryAction];
  const PrimaryIcon = primary.icon;
  const overdue =
    card.dueAt !== null && new Date(card.dueAt).getTime() < (now ?? new Date()).getTime();
  const phone = card.primaryAction === "call" ? telHref(card.contactNumber) : null;

  const onTouchStart = (event: TouchEvent) => {
    const touch = event.touches[0];
    touchStart.current = touch ? { x: touch.clientX, y: touch.clientY } : null;
  };
  const onTouchEnd = (event: TouchEvent) => {
    const start = touchStart.current;
    const touch = event.changedTouches[0];
    touchStart.current = null;
    if (!start || !touch || !onReschedule) return;
    const dx = touch.clientX - start.x;
    const dy = Math.abs(touch.clientY - start.y);
    if (dx <= -SWIPE_MIN_PX && dy < 40) onReschedule(card);
  };

  return (
    <article
      className={cn(
        "flex min-h-[72px] w-full flex-col gap-3 rounded-[1.35rem] border border-eva-v-border bg-card p-3 transition-[border-color,box-shadow] duration-150 hover:border-primary/35 hover:shadow-[var(--eva-shadow-raised)] focus-within:border-primary/35 focus-within:shadow-[var(--eva-shadow-raised)] motion-reduce:transition-none sm:flex-row sm:flex-wrap sm:items-center sm:p-4",
        primaryCard && "eva-panel-soft",
      )}
      aria-label={`${card.contactName}: ${card.reason}`}
      data-testid="lead-card"
      onTouchStart={onTouchStart}
      onTouchEnd={onTouchEnd}
    >
      <Link
        to={venderLeadHref(card.leadId, "conversa")}
        aria-label={`Abrir atendimento de ${card.contactName}`}
        data-lead-link
        onClick={() => onOpen(card)}
        className={cn(
          "min-h-11 min-w-0 flex-1 rounded-[0.9rem]",
          "focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-eva-v-action focus-visible:ring-offset-2 focus-visible:ring-offset-eva-v-surface",
        )}
      >
        <span className="flex items-center gap-3">
          <span
            className={cn(
              "inline-flex size-10 shrink-0 items-center justify-center rounded-full bg-eva-v-action-soft text-sm font-semibold text-foreground",
              card.productCode ? `ring-2 ${PRODUCT_RING[card.productCode]}` : "",
            )}
            {...(card.productCode
              ? { role: "img", "aria-label": VENDER_PRODUCT_LABEL[card.productCode] }
              : { "aria-hidden": true })}
          >
            <span aria-hidden="true">{initialsOf(card.contactName)}</span>
          </span>
          <span className="min-w-0 flex-1 truncate text-[15px] font-semibold text-foreground">
            {card.contactName}
          </span>
        </span>
        {card.dueAt ? (
          <span
            className={cn(
              "mt-0.5 flex items-center gap-1 pl-[3.25rem] text-[13px] tabular-nums",
              overdue ? "text-foreground" : "text-muted-foreground",
            )}
          >
            <Clock3 className={cn("size-4", overdue ? "text-warning" : "")} aria-hidden="true" />
            {overdue ? "Atrasada · " : ""}
            {formatDue(card.dueAt, now)}
          </span>
        ) : null}
        <span className="mt-1 flex items-start gap-2 pl-[3.25rem]">
          <span className="line-clamp-2 min-w-0 flex-1 text-[13px] leading-[18px] text-muted-foreground">
            {card.reason}
          </span>
          {card.unread > 0 ? (
            <span
              className="inline-flex h-5 min-w-5 shrink-0 items-center justify-center rounded-full bg-eva-v-action px-1.5 text-xs font-medium tabular-nums text-eva-v-action-foreground"
              aria-label={`${card.unread} ${card.unread === 1 ? "mensagem não lida" : "mensagens não lidas"}`}
            >
              {card.unread}
            </span>
          ) : null}
        </span>
        {card.stageName || card.contactNumber || card.productCode ? (
          <span className="mt-1 flex flex-wrap gap-x-3 pl-[3.25rem] text-xs text-muted-foreground">
            {card.productCode ? <span>{VENDER_PRODUCT_LABEL[card.productCode]}</span> : null}
            {card.stageName ? <span>{card.stageName}</span> : null}
            {card.contactNumber ? (
              <span className="tabular-nums">{formatPhoneBr(card.contactNumber)}</span>
            ) : null}
          </span>
        ) : null}
      </Link>

      <div className="flex items-center gap-2 sm:shrink-0">
        {phone ? (
          <Button
            asChild
            variant={emphasis ? "default" : "secondary"}
            className="min-h-11 flex-1 sm:flex-none"
          >
            <a href={phone} onClick={() => onOpen(card)}>
              <PrimaryIcon className="mr-2 size-4" aria-hidden="true" />
              {primary.label}
            </a>
          </Button>
        ) : (
          <Button
            asChild
            variant={emphasis ? "default" : "secondary"}
            className="min-h-11 flex-1 sm:flex-none"
          >
            <Link to={venderLeadHref(card.leadId, primary.tab)} onClick={() => onOpen(card)}>
              <PrimaryIcon className="mr-2 size-4" aria-hidden="true" />
              {primary.label}
            </Link>
          </Button>
        )}
        <Button
          type="button"
          variant="ghost"
          className="min-h-11 min-w-11 px-0"
          aria-label={`Mais ações para ${card.contactName}`}
          aria-expanded={menuOpen}
          onClick={() => setMenuOpen((value) => !value)}
        >
          <MoreHorizontal className="size-5" aria-hidden="true" />
        </Button>
      </div>

      {menuOpen ? (
        <div
          className="flex w-full flex-wrap gap-2 border-t border-eva-v-border pt-3"
          role="group"
          aria-label={`Ações de ${card.contactName}`}
        >
          {onReschedule ? (
            <Button
              type="button"
              size="sm"
              variant="outline"
              className="min-h-11"
              onClick={() => onReschedule(card)}
            >
              Reagendar
            </Button>
          ) : null}
          {menu}
        </div>
      ) : null}
    </article>
  );
}
