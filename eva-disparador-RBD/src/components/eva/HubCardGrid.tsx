import { ArrowUpRight } from "lucide-react";
import { Link } from "react-router-dom";
import { GlassCard, StatusBadge } from "@/components/eva";
import type { CLevelDestination } from "@/lib/eva/c-level-spaces";

/**
 * Padrão único de cartão clicável das telas da Diretoria (Sistema EVA, Empresa, Produtos,
 * Integrações...). O cartão inteiro é um link; o selo "Em preparação" só aparece quando pedido.
 */
export function DestinationCard({ destination }: { destination: CLevelDestination }) {
  return (
    <Link
      to={destination.href}
      className="group block h-full rounded-2xl focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-ring focus-visible:ring-offset-2"
    >
      <GlassCard className="flex h-full min-h-36 flex-col p-4 transition group-hover:border-primary/40 group-hover:bg-primary/[0.03] sm:p-5">
        <div className="flex items-start justify-between gap-3">
          <h2 className="text-base font-semibold">{destination.label}</h2>
          <ArrowUpRight
            aria-hidden="true"
            className="size-4 shrink-0 text-muted-foreground transition group-hover:text-primary"
          />
        </div>
        <p className="mt-2 flex-1 text-sm leading-6 text-muted-foreground">
          {destination.description}
        </p>
        {destination.availability === "preparation" ? (
          <StatusBadge tone="info" className="mt-4 w-fit">
            Em preparação
          </StatusBadge>
        ) : null}
      </GlassCard>
    </Link>
  );
}

/** Grade de cartões clicáveis: `grid gap-4 md:grid-cols-2 xl:grid-cols-3`. */
export function SpaceDestinations({
  title,
  destinations,
}: {
  title: string;
  destinations: readonly CLevelDestination[];
}) {
  return (
    <section aria-label={title} className="space-y-3">
      <h2 className="text-xs font-semibold uppercase tracking-[0.2em] text-primary/80">{title}</h2>
      <div className="grid gap-4 md:grid-cols-2 xl:grid-cols-3">
        {destinations.map((destination) => (
          <DestinationCard key={destination.href} destination={destination} />
        ))}
      </div>
    </section>
  );
}
