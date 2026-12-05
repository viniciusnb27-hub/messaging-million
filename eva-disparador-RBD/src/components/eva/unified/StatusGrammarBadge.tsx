import type { HTMLAttributes } from "react";
import { Badge } from "@/components/ui/badge";
import { cn } from "@/lib/utils";

export type StatusGrammar = "planned" | "partial" | "ready" | "blocked" | "unknown";

const labels: Record<StatusGrammar, string> = {
  planned: "Planejado",
  partial: "Parcial",
  ready: "Pronto",
  blocked: "Bloqueado",
  unknown: "Indisponível",
};

const tones: Record<StatusGrammar, string> = {
  planned: "eva-tone-info",
  partial: "eva-tone-warning",
  ready: "eva-tone-success",
  blocked: "eva-tone-danger",
  unknown: "eva-tone-neutral",
};

export interface StatusGrammarBadgeProps extends Omit<HTMLAttributes<HTMLDivElement>, "children"> {
  status: StatusGrammar | string | null | undefined;
  label?: string;
}

export function StatusGrammarBadge({
  status,
  label,
  className,
  ...props
}: StatusGrammarBadgeProps) {
  const safeStatus: StatusGrammar =
    status && status in labels ? (status as StatusGrammar) : "unknown";
  return (
    <Badge
      {...props}
      variant="outline"
      className={cn("rounded-full", tones[safeStatus], className)}
    >
      {label ?? labels[safeStatus]}
    </Badge>
  );
}
