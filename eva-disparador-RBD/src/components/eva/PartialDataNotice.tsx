import { TriangleAlert } from "lucide-react";

/** Shown at the top of summary pages when at least one of their data blocks failed. */
export function PartialDataNotice({ failed, onRetry }: { failed: boolean; onRetry?: () => void }) {
  if (!failed) return null;
  return (
    <div
      role="alert"
      className="flex flex-wrap items-center justify-between gap-3 rounded-2xl border border-warning/40 bg-warning/10 px-4 py-3 text-sm text-foreground"
    >
      <span className="flex items-center gap-2">
        <TriangleAlert className="size-4 shrink-0 text-warning" aria-hidden="true" />
        Parte dos dados desta tela não chegou agora. Os números abaixo podem estar incompletos.
      </span>
      {onRetry ? (
        <button
          type="button"
          onClick={onRetry}
          className="rounded-lg border border-border px-3 py-1.5 text-sm font-medium hover:bg-muted"
        >
          Tentar novamente
        </button>
      ) : null}
    </div>
  );
}
