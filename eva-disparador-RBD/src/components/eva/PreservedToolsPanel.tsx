import { ArrowUpRight, Compass } from "lucide-react";
import { Link } from "react-router-dom";
import { Button } from "@/components/ui/button";
import { GlassCard } from "@/components/eva/primitives";
import { useUserRole } from "@/hooks/useUserRole";
import { getEvaPreservedTools, type EvaNavigationHub } from "@/lib/eva/navigation-migration";

export function PreservedToolsPanel({
  hub,
  compact = false,
  excludePaths = [],
}: {
  hub: EvaNavigationHub;
  compact?: boolean;
  excludePaths?: readonly string[];
}) {
  const { role } = useUserRole();
  const tools = getEvaPreservedTools(hub, role).filter(
    (tool) => !excludePaths.includes(tool.canonicalPath),
  );

  if (!tools.length) return null;

  return (
    <GlassCard className="p-5">
      <div className="flex items-start gap-3">
        <div className="grid size-10 shrink-0 place-items-center rounded-xl border border-primary/20 bg-primary/10 text-primary">
          <Compass className="size-4" aria-hidden="true" />
        </div>
        <div>
          <h2 className="font-semibold">
            {compact ? "Ferramentas complementares" : "Outras ferramentas deste espaço"}
          </h2>
          <p className="mt-1 text-sm leading-6 text-muted-foreground">
            {compact
              ? "Atalhos para ferramentas que não aparecem na navegação principal desta área."
              : "Atalhos para funções que não aparecem no menu. Cada uma abre com as permissões do seu acesso."}
          </p>
        </div>
      </div>

      <div
        className={
          compact ? "mt-4 flex flex-wrap gap-2" : "mt-4 grid gap-3 md:grid-cols-2 xl:grid-cols-3"
        }
      >
        {tools.map((tool) => (
          <div
            key={tool.legacyPath}
            className={
              compact
                ? "rounded-xl border border-border/70 bg-background/25 p-3"
                : "flex min-h-[8.5rem] flex-col rounded-2xl border border-border/70 bg-background/25 p-4"
            }
          >
            <div className={compact ? undefined : "flex-1"}>
              {/* tool.note is an internal migration note, never shown on screen. */}
              <p className="font-medium">{tool.canonicalLabel}</p>
            </div>
            <Button
              asChild
              size="sm"
              variant="outline"
              className={compact ? "mt-2" : "mt-4 justify-between"}
            >
              <Link to={tool.canonicalPath}>
                {compact ? `Abrir ${tool.canonicalLabel.toLocaleLowerCase("pt-BR")}` : "Abrir"}{" "}
                <ArrowUpRight className="size-3.5" />
              </Link>
            </Button>
          </div>
        ))}
      </div>
    </GlassCard>
  );
}
