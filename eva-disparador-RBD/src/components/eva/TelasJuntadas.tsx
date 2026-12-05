import { ArrowUpRight } from "lucide-react";
import { Link } from "react-router-dom";
import { useEvaV11Runtime } from "@/hooks/useEvaV11Runtime";
import { getMergedDestinations } from "@/lib/eva/c-level-navigation";

// Decisão do dono de 26/10 (item 14): telas juntadas a esta tela-mãe saíram do menu da
// Diretoria e aparecem aqui como atalhos. As rotas continuam abrindo.
export function TelasJuntadas({ parentHref }: { parentHref: string }) {
  const runtime = useEvaV11Runtime();
  const items = getMergedDestinations(parentHref, runtime.data);
  if (items.length === 0) return null;
  return (
    <nav aria-label="Também nesta área" className="flex flex-wrap items-center gap-2 text-sm">
      <span className="text-xs font-semibold uppercase tracking-[0.2em] text-primary/80">
        Também nesta área
      </span>
      {items.map((item) => (
        <Link
          key={item.href}
          to={item.href}
          title={item.description}
          className="inline-flex items-center gap-1 rounded-full border border-border/70 bg-card/50 px-3 py-1 transition hover:border-primary/45 hover:bg-primary/[0.04]"
        >
          {item.label}
          <ArrowUpRight className="size-3.5 text-muted-foreground" />
        </Link>
      ))}
    </nav>
  );
}
