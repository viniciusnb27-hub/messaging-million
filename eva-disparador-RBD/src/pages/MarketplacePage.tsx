import { Boxes, Clock3, Store } from "lucide-react";
import { GlassCard, StatusBadge } from "@/components/eva";

const futureModules = [
  "Integrações e parceiros",
  "Aplicativos complementares",
  "Serviços e automações",
];

export default function MarketplacePage() {
  return (
    <section className="space-y-6">
      <div className="flex flex-wrap items-center justify-between gap-4">
        <div>
          <p className="text-sm font-medium text-primary">Ecossistema EVA</p>
          <h1 className="mt-1 text-3xl font-semibold text-foreground">Marketplace</h1>
          <p className="mt-2 text-sm text-muted-foreground">
            Área reservada para organizar módulos e integrações futuras.
          </p>
        </div>
        <StatusBadge tone="info">
          <Clock3 className="size-3.5" />
          Em desenvolvimento
        </StatusBadge>
      </div>

      <div className="grid gap-4 md:grid-cols-3">
        {futureModules.map((title) => (
          <GlassCard key={title} className="min-h-40 p-5">
            <span className="grid size-10 place-items-center rounded-lg border border-primary/25 bg-primary/10 text-primary">
              {title === "Integrações e parceiros" ? (
                <Store className="size-5" />
              ) : (
                <Boxes className="size-5" />
              )}
            </span>
            <h2 className="mt-5 text-base font-semibold text-foreground">{title}</h2>
            <p className="mt-2 text-sm text-muted-foreground">
              Conteúdo será liberado de forma gradual para avaliação da diretoria.
            </p>
          </GlassCard>
        ))}
      </div>
    </section>
  );
}
