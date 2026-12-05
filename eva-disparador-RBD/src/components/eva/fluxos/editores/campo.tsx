import type { ReactNode } from "react";
import { Label } from "@/components/ui/label";
import { cn } from "@/lib/utils";

export function Campo({
  id,
  rotulo,
  erro,
  ajuda,
  children,
}: {
  id: string;
  rotulo: string;
  erro?: string;
  ajuda?: string;
  children: ReactNode;
}) {
  return (
    <div className="space-y-1.5">
      <Label htmlFor={id}>{rotulo}</Label>
      {children}
      {ajuda && !erro ? <p className="text-xs text-muted-foreground">{ajuda}</p> : null}
      {erro ? (
        <p role="alert" className="text-xs text-destructive">
          {erro}
        </p>
      ) : null}
    </div>
  );
}

export const classeSelect = cn(
  "flex h-10 w-full rounded-md border border-input bg-background px-3 py-2 text-sm",
  "ring-offset-background focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-ring",
  "disabled:cursor-not-allowed disabled:opacity-50",
);

export function Aviso({
  children,
  tom = "info",
}: {
  children: ReactNode;
  tom?: "info" | "alerta";
}) {
  return (
    <p
      className={cn(
        "rounded-md border px-3 py-2 text-xs",
        tom === "alerta"
          ? "border-warning/40 bg-warning/10"
          : "border-border bg-muted/40 text-muted-foreground",
      )}
    >
      {children}
    </p>
  );
}
