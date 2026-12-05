import type { ReactNode } from "react";
import { GlassCard } from "@/components/eva/primitives";
export interface NextActionCardProps {
  title: string;
  description: string;
  action?: ReactNode;
  disabled?: boolean;
  className?: string;
}
export function NextActionCard({
  title,
  description,
  action,
  disabled = false,
  className,
}: NextActionCardProps) {
  return (
    <GlassCard className={className}>
      <h3 className="font-semibold">{title}</h3>
      <p className="mt-1 text-sm text-muted-foreground">{description}</p>
      {action ? (
        <div
          className={disabled ? "pointer-events-none mt-4 opacity-50" : "mt-4"}
          aria-disabled={disabled}
        >
          {action}
        </div>
      ) : null}
    </GlassCard>
  );
}
