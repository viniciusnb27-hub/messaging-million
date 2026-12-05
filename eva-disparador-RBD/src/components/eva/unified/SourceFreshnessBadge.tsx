import { Badge } from "@/components/ui/badge";
import { cn } from "@/lib/utils";
export type SourceFreshness = "fresh" | "stale" | "unknown";
const labels: Record<SourceFreshness, string> = {
  fresh: "Fonte atual",
  stale: "Fonte desatualizada",
  unknown: "Fonte não verificada",
};
export interface SourceFreshnessBadgeProps {
  freshness: SourceFreshness | string | null | undefined;
  className?: string;
}
export function SourceFreshnessBadge({ freshness, className }: SourceFreshnessBadgeProps) {
  const safe = freshness === "fresh" || freshness === "stale" ? freshness : "unknown";
  return (
    <Badge
      variant="outline"
      className={cn(
        "rounded-full",
        safe === "fresh"
          ? "eva-tone-success"
          : safe === "stale"
            ? "eva-tone-warning"
            : "eva-tone-neutral",
        className,
      )}
    >
      {labels[safe]}
    </Badge>
  );
}
