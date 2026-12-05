"use client";

import { Check, Footprints, ListChecks, MessageSquareText, Search } from "lucide-react";
import { Sheet, SheetClose, SheetContent, SheetDescription, SheetHeader, SheetTitle, SheetTrigger } from "@/components/ui/sheet";
import type { WorldInteractionMenuAction } from "@/features/mobimedical/gaming/runtime/playcanvas-engine-adapter";
import { cn } from "@/lib/utils";

type WorldInteractionMenuProps = {
  actions: readonly WorldInteractionMenuAction[];
  disabled?: boolean;
  onAction: (targetId: string) => void;
  showConversationAction: boolean;
  onConversation: () => void;
};

export function WorldInteractionMenu({
  actions,
  disabled = false,
  onAction,
  showConversationAction,
  onConversation,
}: WorldInteractionMenuProps) {
  const renderAction = (action: WorldInteractionMenuAction, closeOnSelect = false) => {
    const Icon = action.kind === "npc"
      ? MessageSquareText
      : action.completed
        ? Check
        : action.pending
          ? Footprints
          : Search;
    const button = (
      <button
        type="button"
        disabled={disabled || action.disabled}
        onClick={() => onAction(action.id)}
        className={cn(
          "flex min-h-12 items-center gap-2 rounded-2xl border px-4 py-3 text-left text-sm font-medium shadow-[0_14px_40px_rgba(0,0,0,0.4)] backdrop-blur-xl transition focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-[#79F3F4]",
          action.kind === "npc" ? "border-[#79F3F4]/55 bg-[#032239]/90 text-white" : "border-white/10 bg-[#03111D]/88 text-slate-100",
          action.pending && "border-[#31C8CE]/60 bg-[#08354C]/92",
          action.completed && "border-[#22C55E]/60 bg-[#102F1B]/92 text-[#D6FBE1]",
          action.active && "border-[#79F3F4] ring-1 ring-[#79F3F4]/50",
          (disabled || action.disabled) && "cursor-not-allowed opacity-55",
          closeOnSelect ? "w-full" : "shrink-0"
        )}
      >
        <Icon className={cn("size-4 shrink-0", action.completed ? "text-[#86EFAC]" : "text-[#79F3F4]")} />
        <span>{action.label}</span>
      </button>
    );
    return closeOnSelect ? <SheetClose key={action.id} asChild>{button}</SheetClose> : <span key={action.id}>{button}</span>;
  };

  return (
    <>
      <div className="absolute inset-x-4 bottom-5 z-30 hidden max-h-28 flex-wrap justify-center gap-2 overflow-y-auto md:flex">
        {actions.map((action) => renderAction(action))}
      </div>

      <Sheet>
        <SheetTrigger asChild>
          <button type="button" className="absolute bottom-5 left-4 z-30 flex min-h-12 items-center gap-2 rounded-2xl border border-[#79F3F4]/50 bg-[#03111D]/94 px-4 py-3 text-sm font-semibold text-white shadow-xl backdrop-blur md:hidden">
            <ListChecks className="size-5 text-[#79F3F4]" />Ações
          </button>
        </SheetTrigger>
        <SheetContent side="bottom" className="max-h-[72svh] rounded-t-[20px] border-[#31C8CE]/25 bg-[#03111D] px-4 pb-[calc(1rem+env(safe-area-inset-bottom))] text-white">
          <SheetHeader>
            <SheetTitle className="text-white">Escolha sua próxima ação</SheetTitle>
            <SheetDescription className="text-slate-300">O consultor caminhará até o alvo antes de conversar ou investigar.</SheetDescription>
          </SheetHeader>
          <div className="grid gap-2 overflow-y-auto pb-2">{actions.map((action) => renderAction(action, true))}</div>
        </SheetContent>
      </Sheet>

      {showConversationAction ? (
        <button
          type="button"
          onClick={onConversation}
          className="absolute bottom-20 left-1/2 z-30 flex min-h-12 -translate-x-1/2 items-center gap-2 rounded-2xl border border-[#79F3F4]/65 bg-[#03111D]/94 px-4 py-3 text-sm font-semibold text-white shadow-[0_16px_48px_rgba(0,0,0,0.5)] backdrop-blur focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-[#79F3F4]"
        >
          <MessageSquareText className="size-5 text-[#79F3F4]" />
          Conversar com Marina
        </button>
      ) : null}
    </>
  );
}
