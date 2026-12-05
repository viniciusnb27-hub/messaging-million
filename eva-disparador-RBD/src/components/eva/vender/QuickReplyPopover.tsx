import { useCallback, useMemo, useState } from "react";
import type { KeyboardEvent } from "react";
import { cn } from "@/lib/utils";
import type { QuickReply } from "@/lib/eva/seller-tools-client";

/** Máximo de respostas na lista; o resto some ao refinar a busca. */
const MAX_VISIBLE = 6;

const fold = (value: string) =>
  value.normalize("NFD").replace(/[̀-ͯ]/g, "").toLocaleLowerCase("pt-BR");

/**
 * Texto digitado depois da última "/" quando ela abre uma resposta rápida: no começo do campo ou
 * depois de espaço/quebra de linha, sem espaço depois dela. `null` = não há comando.
 */
// eslint-disable-next-line react-refresh/only-export-components
export function detectSlashQuery(text: string): string | null {
  const match = /(?:^|\s)\/([^\s/]*)$/.exec(text);
  return match ? match[1] : null;
}

// eslint-disable-next-line react-refresh/only-export-components
export function filterQuickReplies(replies: readonly QuickReply[], query: string): QuickReply[] {
  const needle = fold(query.trim());
  return replies
    .filter((reply) => reply.active)
    .filter(
      (reply) => !needle || fold(reply.title).includes(needle) || fold(reply.body).includes(needle),
    )
    .slice(0, MAX_VISIBLE);
}

/** Troca o "/comando" final pelo texto da resposta. O resto do que foi digitado fica como está. */
// eslint-disable-next-line react-refresh/only-export-components
export function applyQuickReply(text: string, reply: Pick<QuickReply, "body">): string {
  const query = detectSlashQuery(text);
  if (query === null) return text;
  return text.slice(0, text.length - query.length - 1) + reply.body;
}

type SlashOptions = {
  text: string;
  onTextChange: (next: string) => void;
  replies: readonly QuickReply[];
  /** Chamado depois de inserir, para devolver o foco ao campo. */
  onPicked?: () => void;
};

/** Estado do "/" no campo de mensagem: lista filtrada, item ativo e teclas (setas, Enter, Esc). */
// eslint-disable-next-line react-refresh/only-export-components
export function useQuickReplySlash({ text, onTextChange, replies, onPicked }: SlashOptions) {
  const [activeIndex, setActiveIndex] = useState(0);
  const [dismissedFor, setDismissedFor] = useState<string | null>(null);
  const query = detectSlashQuery(text);
  const matches = useMemo(
    () => (query === null ? [] : filterQuickReplies(replies, query)),
    [query, replies],
  );
  const open = query !== null && replies.length > 0 && dismissedFor !== text;
  const safeIndex = Math.min(activeIndex, Math.max(matches.length - 1, 0));

  const pick = useCallback(
    (reply: QuickReply) => {
      onTextChange(applyQuickReply(text, reply));
      setActiveIndex(0);
      onPicked?.();
    },
    [onPicked, onTextChange, text],
  );

  /** Devolve `true` quando a tecla foi usada pela lista (o campo não deve tratá-la). */
  const handleKeyDown = useCallback(
    (event: KeyboardEvent<HTMLTextAreaElement>): boolean => {
      if (!open) return false;
      if (event.key === "Escape") {
        event.preventDefault();
        setDismissedFor(text);
        return true;
      }
      if (matches.length === 0) return false;
      if (event.key === "ArrowDown" || event.key === "ArrowUp") {
        event.preventDefault();
        const step = event.key === "ArrowDown" ? 1 : -1;
        setActiveIndex((safeIndex + step + matches.length) % matches.length);
        return true;
      }
      if (event.key === "Enter" || event.key === "Tab") {
        event.preventDefault();
        pick(matches[safeIndex]);
        return true;
      }
      return false;
    },
    [matches, open, pick, safeIndex, text],
  );

  return {
    open,
    query: query ?? "",
    matches,
    activeIndex: safeIndex,
    setActiveIndex,
    pick,
    handleKeyDown,
  };
}

type PopoverProps = {
  id: string;
  query: string;
  matches: readonly QuickReply[];
  activeIndex: number;
  onActiveChange: (index: number) => void;
  onPick: (reply: QuickReply) => void;
};

/** Lista de respostas rápidas acima do campo. Escolher insere o texto no campo (não copia). */
export function QuickReplyPopover({
  id,
  query,
  matches,
  activeIndex,
  onActiveChange,
  onPick,
}: PopoverProps) {
  return (
    <div
      className="absolute inset-x-0 bottom-full z-20 mb-2 overflow-hidden rounded-[1.35rem] border bg-popover text-popover-foreground shadow-lg"
      data-testid="quick-reply-popover"
    >
      {matches.length === 0 ? (
        <p className="px-3 py-3 text-sm text-muted-foreground" role="status">
          {query
            ? "Nenhuma resposta rápida com esse nome. Apague a barra para escrever normalmente."
            : "Você ainda não tem respostas rápidas cadastradas."}
        </p>
      ) : (
        <ul
          id={id}
          role="listbox"
          aria-label="Respostas rápidas"
          className="max-h-64 overflow-y-auto"
        >
          {matches.map((reply, index) => (
            <li
              key={reply.id}
              role="option"
              aria-selected={index === activeIndex}
              onMouseEnter={() => onActiveChange(index)}
              // mouseDown (e não click) para o campo não perder o foco antes de receber o texto.
              onMouseDown={(event) => {
                event.preventDefault();
                onPick(reply);
              }}
              className={cn(
                "min-h-11 cursor-pointer px-3 py-2 text-sm",
                index === activeIndex ? "bg-muted" : "hover:bg-muted/60",
              )}
            >
              <p className="font-medium">{reply.title}</p>
              <p className="line-clamp-1 text-xs text-muted-foreground">{reply.body}</p>
            </li>
          ))}
        </ul>
      )}
    </div>
  );
}
