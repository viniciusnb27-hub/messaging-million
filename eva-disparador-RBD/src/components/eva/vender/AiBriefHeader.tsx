import { useState } from "react";
import { Bot, ChevronDown, ChevronUp } from "lucide-react";
import { Skeleton } from "@/components/ui/skeleton";
import { Button } from "@/components/ui/button";
import { cn } from "@/lib/utils";
import {
  describeCaptured,
  describePayment,
  roleLabel,
  type HandoffBrief,
} from "@/lib/eva/seller-handoff-client";

const TONE_CLASS = {
  neutral: "text-muted-foreground",
  warning: "text-warning",
  success: "text-success",
  danger: "text-destructive",
} as const;

export type AiBriefHeaderProps = {
  brief: HandoffBrief | null;
  loading?: boolean;
  /** Erro ao ler a ficha: a conversa segue funcionando, só o resumo some. */
  failed?: boolean;
  onRetry?: () => void;
};

/**
 * Resumo da IA fixo no topo da conversa: o que ela captou, proposta e pagamento e a última fala
 * do cliente. Recolhido mostra 3 linhas; aberto mostra as últimas mensagens da ficha.
 */
export function AiBriefHeader({
  brief,
  loading = false,
  failed = false,
  onRetry,
}: AiBriefHeaderProps) {
  const [expanded, setExpanded] = useState(false);

  if (loading) {
    return (
      <div
        className="space-y-2 border-b border-eva-v-border bg-eva-v-surface-raised px-4 py-3"
        role="status"
        aria-label="Carregando o resumo da IA"
      >
        <Skeleton className="h-3 w-2/3" />
        <Skeleton className="h-3 w-1/2" />
        <Skeleton className="h-3 w-3/5" />
      </div>
    );
  }

  if (failed) {
    return (
      <div className="flex items-center justify-between gap-2 border-b border-eva-v-border bg-eva-v-surface-raised px-4 py-2 text-xs text-muted-foreground">
        <span>Não foi possível carregar o resumo da IA. A conversa continua funcionando.</span>
        {onRetry ? (
          <Button size="sm" variant="outline" className="min-h-11 sm:min-h-8" onClick={onRetry}>
            Tentar novamente
          </Button>
        ) : null}
      </div>
    );
  }

  if (!brief) {
    return (
      <div className="border-b border-eva-v-border bg-eva-v-surface-raised px-4 py-2 text-xs text-muted-foreground">
        A IA ainda não passou um resumo deste cliente. Leia a conversa abaixo.
      </div>
    );
  }

  const captured = describeCaptured(brief.captured);
  const payment = describePayment(brief);
  const lastMessages = brief.lastMessages.slice(-4);
  const lineClass = expanded ? "" : "truncate";

  return (
    <section
      className="border-b border-eva-v-border bg-eva-v-surface-raised px-4 py-2 text-sm"
      aria-label="Resumo da IA"
    >
      <div className="flex items-start gap-2">
        <Bot className="mt-0.5 h-4 w-4 shrink-0 text-eva-v-action" aria-hidden="true" />
        <div className="min-w-0 flex-1 space-y-0.5">
          <p className={lineClass}>
            <span className="font-medium">A IA captou: </span>
            {captured.length > 0 ? captured.join(" · ") : "ainda nada além do contato."}
          </p>
          <p className={cn(lineClass, TONE_CLASS[payment.tone])}>
            <span className="font-medium text-foreground">Proposta e pagamento: </span>
            {payment.label}
          </p>
          <p className={lineClass}>
            <span className="font-medium">Última fala do cliente: </span>
            {brief.lastCustomerMessage ? `“${brief.lastCustomerMessage}”` : "sem mensagem ainda."}
          </p>
        </div>
        <Button
          type="button"
          variant="ghost"
          size="icon"
          className="size-11 shrink-0 sm:size-8"
          onClick={() => setExpanded((current) => !current)}
          aria-expanded={expanded}
          aria-label={expanded ? "Recolher resumo da IA" : "Ver mais do resumo da IA"}
        >
          {expanded ? (
            <ChevronUp className="h-4 w-4" aria-hidden="true" />
          ) : (
            <ChevronDown className="h-4 w-4" aria-hidden="true" />
          )}
        </Button>
      </div>
      {expanded && lastMessages.length > 0 ? (
        <ul className="mt-2 space-y-1 border-t border-eva-v-border pt-2 text-xs text-muted-foreground">
          {lastMessages.map((message, index) => (
            <li key={`${message.at}-${index}`}>
              <span className="font-medium text-foreground">{roleLabel(message.role)}: </span>
              {message.text}
            </li>
          ))}
        </ul>
      ) : null}
    </section>
  );
}
