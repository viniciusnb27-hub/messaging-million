import type { ReactNode } from "react";
import { Button } from "@/components/ui/button";
import { EmptyState, ErrorState, GlassCard } from "@/components/eva/primitives";
import { looksPortuguese } from "@/lib/eva/conversation-errors";

/** Estado de carregando: esqueleto, com aviso para leitor de tela. */
export function LoadingState({
  rows = 4,
  label = "Carregando dados",
}: {
  rows?: number;
  label?: string;
}) {
  return (
    <div
      className="grid gap-4 md:grid-cols-2 xl:grid-cols-4"
      role="status"
      aria-busy="true"
      aria-label={label}
    >
      {Array.from({ length: rows }).map((_, index) => (
        <GlassCard key={index} className="p-5">
          <div className="h-4 w-28 animate-pulse rounded bg-muted" />
          <div className="mt-4 h-9 w-36 animate-pulse rounded bg-muted" />
          <div className="mt-3 h-3 w-44 animate-pulse rounded bg-muted" />
        </GlassCard>
      ))}
    </div>
  );
}

/** Estado vazio: diz o que falta e, quando houver, o que fazer. */
export function EmptyDataState({
  title = "Nada por aqui ainda",
  description,
  action,
}: {
  title?: string;
  description: string;
  action?: ReactNode;
}) {
  return <EmptyState title={title} description={description} action={action} />;
}

const FRIENDLY_ERROR =
  "Os dados desta tela não chegaram agora. Tente de novo em alguns segundos; se continuar, avise a equipe de tecnologia.";

/**
 * Estado de erro. A mensagem vem em português: texto técnico em inglês nunca
 * chega à tela (só entra, como detalhe, uma mensagem que já está em português).
 * `compact` é o aviso curto dentro de uma seção, sem a ilustração grande.
 */
export function ErrorDataState({
  message,
  onRetry,
  title = "Não foi possível carregar esta tela",
  compact = false,
}: {
  message?: string;
  onRetry?: () => void;
  title?: string;
  compact?: boolean;
}) {
  const description =
    message && looksPortuguese(message) ? `${FRIENDLY_ERROR} Detalhe: ${message}` : FRIENDLY_ERROR;
  if (compact) {
    return (
      <GlassCard className="eva-tone-danger flex flex-col gap-3 p-4 text-sm sm:flex-row sm:items-center sm:justify-between">
        <p role="alert">{description}</p>
        {onRetry ? (
          <Button variant="outline" size="sm" onClick={onRetry}>
            Tentar novamente
          </Button>
        ) : null}
      </GlassCard>
    );
  }
  return (
    <ErrorState
      title={title}
      description={description}
      actions={
        onRetry ? [{ label: "Tentar novamente", onClick: onRetry, variant: "outline" }] : undefined
      }
    />
  );
}
