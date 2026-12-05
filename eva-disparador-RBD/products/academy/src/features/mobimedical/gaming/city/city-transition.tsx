import type { CityTravelState } from "@/features/mobimedical/gaming/city/city-travel-controller";

type CityTransitionProps = {
  status: CityTravelState;
  destinationLabel?: string;
  reducedMotion: boolean;
};

const copyByState: Record<Exclude<CityTravelState, "idle">, { title: string; body: string }> = {
  preloading: {
    title: "Preparando distrito",
    body: "Manifesto, rota e restaurante estão sendo pré-carregados.",
  },
  walking: {
    title: "Consultor em deslocamento",
    body: "A caminho do distrito selecionado.",
  },
  arrived: {
    title: "Chegada confirmada",
    body: "Ponto de entrada alinhado; falta apenas abrir o briefing.",
  },
  transitioning: {
    title: "Abrindo restaurante",
    body: "Preparando o próximo ambiente da missão.",
  },
};

export function CityTransition({ status, destinationLabel, reducedMotion }: CityTransitionProps) {
  const active = status !== "idle";
  const copy = active ? copyByState[status] : null;
  if (!active || !copy) return <span id="city-travel-status" className="sr-only">Consultor pronto.</span>;
  return (
    <span id="city-travel-status" role="status" aria-live="polite" className="sr-only" data-reduced-motion={reducedMotion}>
      {copy.title}. {destinationLabel ? `${destinationLabel}. ` : ""}{copy.body}
    </span>
  );
}
