import type { ReactNode } from "react";
import { GlassCard } from "@/components/eva/primitives";
import { StatusGrammarBadge, type StatusGrammar } from "./StatusGrammarBadge";

export interface ReadinessStateCardProps {
  title: string;
  description: string;
  state: StatusGrammar | string | null | undefined;
  detail?: ReactNode;
  className?: string;
}

export function ReadinessStateCard({
  title,
  description,
  state,
  detail,
  className,
}: ReadinessStateCardProps) {
  return (
    <GlassCard className={className}>
      <div className="flex items-start justify-between gap-4">
        <div>
          <h3 className="font-semibold">{title}</h3>
          <p className="mt-1 text-sm text-muted-foreground">{description}</p>
        </div>
        <StatusGrammarBadge status={state} />
      </div>
      {detail ? <div className="mt-4 text-sm text-muted-foreground">{detail}</div> : null}
    </GlassCard>
  );
}
