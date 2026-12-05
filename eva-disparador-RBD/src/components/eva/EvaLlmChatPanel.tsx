import { FormEvent, useState } from "react";
import { Bot, LockKeyhole, Send, Sparkles } from "lucide-react";
import { Button } from "@/components/ui/button";
import { GlassCard, StatusBadge } from "./primitives";

export type EvaLlmChatMessage = {
  id: string;
  role: "assistant" | "user";
  content: string;
};

export type EvaLlmChatPanelProps = {
  messages?: EvaLlmChatMessage[];
  providerLabel?: string;
  statusLabel?: string;
  modeLabel?: string;
  /** Adapter seam for a future gateway; this component never performs network calls. */
  onSend?: (message: string) => void | Promise<void>;
};

const initialMessage: EvaLlmChatMessage = {
  id: "eva-welcome",
  role: "assistant",
  content:
    "O assistente de IA está temporariamente indisponível. Você ainda pode usar as demais ferramentas da EVA.",
};

/** Presentational seam for the future governed EVA LLM chat. It performs no provider calls. */
export function EvaLlmChatPanel({
  messages = [initialMessage],
  providerLabel,
  statusLabel = "Assistente temporariamente indisponível",
  modeLabel = "Pausado",
  onSend,
}: EvaLlmChatPanelProps) {
  const [draft, setDraft] = useState("");
  const [isSending, setIsSending] = useState(false);

  async function submit(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    const message = draft.trim();
    if (!message || !onSend || isSending) return;
    setIsSending(true);
    try {
      await onSend(message);
      setDraft("");
    } finally {
      setIsSending(false);
    }
  }

  return (
    <GlassCard className="overflow-hidden p-0" data-testid="eva-llm-chat-panel">
      <div className="border-b border-border bg-gradient-to-r from-cyan-500/[0.12] to-transparent p-5 sm:p-6">
        <div className="flex flex-wrap items-start justify-between gap-4">
          <div className="flex items-start gap-3">
            <div className="grid size-11 shrink-0 place-items-center rounded-2xl bg-primary/15 text-primary">
              <Sparkles className="size-5" aria-hidden="true" />
            </div>
            <div>
              <p className="text-xs font-semibold uppercase tracking-[0.23em] text-primary">
                Inteligência EVA
              </p>
              <h2 className="mt-2 text-xl font-semibold tracking-[-0.035em] text-foreground">
                Converse com a EVA
              </h2>
              <p className="mt-1 text-sm text-muted-foreground">
                {onSend
                  ? "Seu espaço para testar o LLM com contexto governado."
                  : "O assistente de IA está temporariamente indisponível."}
              </p>
            </div>
          </div>
          <div className="flex flex-wrap gap-2">
            <StatusBadge tone={onSend ? "success" : "neutral"}>{statusLabel}</StatusBadge>
            <StatusBadge tone="info">{modeLabel}</StatusBadge>
          </div>
        </div>
        {onSend ? (
          <div className="mt-4 flex items-center gap-2 text-xs text-muted-foreground">
            <Bot className="size-3.5 text-primary" aria-hidden="true" />
            {providerLabel && <span>{providerLabel}</span>}
            {providerLabel && <span aria-hidden="true">·</span>}
            <LockKeyhole className="size-3.5" aria-hidden="true" />
            <span>sem efeitos externos</span>
          </div>
        ) : null}
      </div>
      <div className="space-y-3 p-5 sm:p-6" aria-live="polite" aria-busy={isSending}>
        {messages.map((message) => (
          <div
            key={message.id}
            className={message.role === "user" ? "flex justify-end" : "flex justify-start"}
          >
            <div
              className={
                message.role === "user"
                  ? "max-w-[85%] rounded-2xl rounded-br-md bg-primary px-4 py-3 text-sm text-primary-foreground"
                  : "max-w-[85%] rounded-2xl rounded-bl-md border border-border bg-foreground/[0.045] px-4 py-3 text-sm leading-6 text-foreground"
              }
            >
              {message.content}
            </div>
          </div>
        ))}
      </div>
      <form onSubmit={submit} className="flex gap-2 border-t border-border p-4 sm:p-5">
        <label htmlFor="eva-llm-message" className="sr-only">
          Mensagem para a inteligência da EVA
        </label>
        <input
          id="eva-llm-message"
          value={draft}
          onChange={(event) => setDraft(event.target.value)}
          placeholder={
            onSend
              ? "Pergunte algo à inteligência da EVA..."
              : "Assistente temporariamente indisponível"
          }
          className="min-w-0 flex-1 rounded-xl border border-border bg-foreground/[0.045] px-4 py-2.5 text-sm text-foreground outline-none transition placeholder:text-muted-foreground focus:border-primary/50 focus:ring-2 focus:ring-primary/20"
          disabled={!onSend || isSending}
        />
        <Button
          type="submit"
          size="icon"
          className="size-11 shrink-0 rounded-xl"
          disabled={!onSend || isSending || !draft.trim()}
          aria-label="Enviar mensagem"
        >
          <Send className="size-4" aria-hidden="true" />
        </Button>
      </form>
    </GlassCard>
  );
}
