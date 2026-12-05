"use client";

import { useRef, useState } from "react";
import { Check, MessageSquareText, Search } from "lucide-react";
import { Progress } from "@/components/ui/progress";
import { resolveGameAssetUrl } from "@/features/mobimedical/gaming/asset-loader";
import type { GameAssetHotspot } from "@/features/mobimedical/gaming/asset-manifest-schema";
import { RestaurantPlayCanvasScene } from "@/features/mobimedical/gaming/components/restaurant-playcanvas-scene";
import type { SceneVisualCommand } from "@/features/mobimedical/gaming/runtime/runtime-events";
import type { GameClue, GameProfileSummary } from "@/features/mobimedical/gaming/types";
import { useGameSceneAssets, type SceneLoadMetrics } from "@/features/mobimedical/gaming/use-game-scene-assets";
import { cn } from "@/lib/utils";

type RestaurantSceneProps = {
  clues: GameClue[];
  discoveredClueIds: string[];
  essentialMode: boolean;
  reducedMotion: boolean;
  qualityPreference: GameProfileSummary["qualityPreference"];
  onClueInteract: (clueId: string) => void;
  onNpcApproach: () => void;
  onSceneLoaded: (metrics: SceneLoadMetrics) => void;
  onWebGlUnavailable: () => void;
  visualCommand?: SceneVisualCommand | null;
};

function SceneHotspot({
  hotspot,
  discovered,
  onInteract,
}: {
  hotspot: GameAssetHotspot;
  discovered: boolean;
  onInteract: () => void;
}) {
  const marina = hotspot.id === "marina-rocha";
  const Icon = marina ? MessageSquareText : discovered ? Check : Search;
  return (
    <button
      type="button"
      aria-label={hotspot.label}
      title={hotspot.label}
      disabled={discovered}
      onClick={onInteract}
      className={cn(
        "group absolute hidden size-11 -translate-x-1/2 -translate-y-1/2 place-items-center rounded-full border shadow-[0_0_0_5px_rgba(49,200,206,0.08),0_12px_28px_rgba(0,0,0,0.5)] backdrop-blur-sm transition focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-white md:grid",
        marina
          ? "border-[#79F3F4] bg-[#032239]/90 text-[#79F3F4] hover:scale-110"
          : discovered
            ? "border-[#22C55E]/70 bg-[#123522]/90 text-[#BBF7D0]"
            : "border-[#31C8CE]/70 bg-[#03111D]/86 text-white hover:scale-110 hover:bg-[#07304A]"
      )}
      style={{ left: `${hotspot.x}%`, top: `${hotspot.y}%` }}
    >
      <Icon className="size-5" />
      <span className="pointer-events-none absolute left-1/2 top-[calc(100%+0.5rem)] hidden -translate-x-1/2 whitespace-nowrap rounded-lg border border-white/10 bg-[#03111D]/95 px-2 py-1 text-[11px] font-medium text-white shadow-xl group-hover:block group-focus-visible:block">{hotspot.label}</span>
    </button>
  );
}

export function RestaurantScene({
  clues,
  discoveredClueIds,
  essentialMode,
  reducedMotion,
  qualityPreference,
  onClueInteract,
  onNpcApproach,
  onSceneLoaded,
  onWebGlUnavailable,
  visualCommand,
}: RestaurantSceneProps) {
  const imageRef = useRef<HTMLImageElement | null>(null);
  const [interactionHint, setInteractionHint] = useState("Explore os marcadores ou aproxime-se de Marina para iniciar a conversa.");
  const assets = useGameSceneAssets({
    scene: "restaurant",
    essentialMode,
    qualityPreference,
    onReady: onSceneLoaded,
    onError: onWebGlUnavailable,
  });

  const moveParallax = (clientX: number, clientY: number, element: HTMLElement) => {
    if (!imageRef.current || reducedMotion) return;
    const bounds = element.getBoundingClientRect();
    const x = ((clientX - bounds.left) / bounds.width - 0.5) * -8;
    const y = ((clientY - bounds.top) / bounds.height - 0.5) * -5;
    imageRef.current.style.transform = `translate3d(${x}px, ${y}px, 0) scale(1.035)`;
  };

  if (essentialMode || assets.mode === "essential") {
    return (
      <div className="grid min-h-[58svh] place-items-center bg-[#06172C] px-6 text-center sm:min-h-[500px]" role="img" aria-label="Modo essencial da missão Restaurante Sabor e Brasa">
        <div className="max-w-sm">
          <p className="text-sm font-semibold text-[#A7F4F5]">Modo Essencial ativo</p>
          <p className="mt-2 text-sm leading-6 text-slate-300">Você está na entrada do Sabor & Brasa. Marina aguarda a conversa; a cozinha aberta e a operação noturna oferecem pistas sobre turnos, faltas e acesso à saúde.</p>
        </div>
      </div>
    );
  }

  const restaurant = assets.manifest?.scenes.restaurant;
  const clueIds = new Set(clues.map((clue) => clue.id));
  const visibleHotspotIds = new Set([
    "marina-rocha",
    ...(restaurant?.hotspots
      .filter((hotspot) => hotspot.id !== "marina-rocha" && clueIds.has(hotspot.id) && !discoveredClueIds.includes(hotspot.id))
      .slice(0, 1)
      .map((hotspot) => hotspot.id) ?? []),
  ]);

  return (
    <figure
      className="relative min-h-[72svh] overflow-hidden bg-[#020B14] sm:min-h-[680px] lg:min-h-[calc(100svh-2rem)]"
      aria-label={assets.mode === "full3d" ? "Restaurante Sabor e Brasa em ambiente 3D navegável" : "Cenário híbrido interativo do restaurante Sabor e Brasa"}
      onPointerMove={(event) => { if (assets.mode === "hybrid") moveParallax(event.clientX, event.clientY, event.currentTarget); }}
      onPointerLeave={() => { if (imageRef.current) imageRef.current.style.transform = "translate3d(0,0,0) scale(1.035)"; }}
    >
      {restaurant && assets.manifest && assets.mode === "full3d" ? (
        <RestaurantPlayCanvasScene
          manifest={assets.manifest}
          quality={assets.quality}
          reducedMotion={reducedMotion}
          onNpcApproach={() => {
            setInteractionHint("Marina está pronta. Escolha uma condução no painel de conversa.");
            onNpcApproach();
          }}
          onClueDiscovered={onClueInteract}
          onFirstInteractiveFrame={assets.reportRuntimeReady}
          visualCommand={visualCommand}
          onError={onWebGlUnavailable}
        />
      ) : null}
      {restaurant && assets.manifest && assets.mode === "hybrid" ? (
        <picture>
          <source media="(max-width: 767px)" srcSet={resolveGameAssetUrl(assets.manifest, restaurant.hybrid.mobileBackground)} type="image/avif" />
          <source srcSet={resolveGameAssetUrl(assets.manifest, restaurant.hybrid.desktopBackground)} type="image/avif" />
          <img
            ref={imageRef}
            src={resolveGameAssetUrl(assets.manifest, restaurant.hybrid.desktopFallback)}
            alt="Consultor MobiMedical diante de Marina Rocha em um restaurante contemporâneo com cozinha aberta"
            className="absolute inset-0 size-full object-cover object-center transition-transform duration-700 ease-out"
          />
        </picture>
      ) : null}
      <div className="pointer-events-none absolute inset-0 bg-[linear-gradient(90deg,rgba(1,8,14,0.28),transparent_34%,transparent_74%,rgba(1,8,14,0.16)),linear-gradient(180deg,rgba(1,8,14,0.12),transparent_50%,rgba(1,8,14,0.38))]" />
      <div className="pointer-events-none absolute inset-0 shadow-[inset_0_0_76px_rgba(0,6,12,0.48)]" />

      {assets.mode === "hybrid" ? restaurant?.hotspots.map((hotspot) => {
        if (!visibleHotspotIds.has(hotspot.id)) return null;
        const discovered = discoveredClueIds.includes(hotspot.id);
        return (
          <SceneHotspot
            key={hotspot.id}
            hotspot={hotspot}
            discovered={discovered}
            onInteract={() => {
              if (hotspot.id === "marina-rocha") {
                setInteractionHint("Marina está pronta. Escolha uma condução no painel de conversa.");
                onNpcApproach();
              } else {
                setInteractionHint(`${hotspot.label}: pista registrada no checkpoint.`);
                onClueInteract(hotspot.id);
              }
            }}
          />
        );
      }) : null}

      <button
        type="button"
        onClick={() => { setInteractionHint("Marina está pronta. Escolha uma condução no painel de conversa."); onNpcApproach(); }}
        className={cn("absolute bottom-20 left-1/2 z-20 min-h-12 -translate-x-1/2 items-center gap-2 whitespace-nowrap rounded-2xl border border-[#31C8CE]/60 bg-[#03111D]/92 px-4 py-3 text-sm font-semibold text-white shadow-[0_14px_40px_rgba(0,0,0,0.5)] backdrop-blur-xl focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-[#79F3F4] md:bottom-6", assets.mode === "hybrid" ? "flex" : "hidden")}
      >
        <MessageSquareText className="size-5 text-[#79F3F4]" />Conversar com Marina
      </button>

      <figcaption className={cn("absolute bottom-3 left-3 right-3 z-20 flex flex-col gap-2 sm:left-4 sm:right-auto sm:max-w-md", assets.mode === "full3d" && "hidden sm:flex")}>
        <span className="w-fit rounded-lg border border-[#31C8CE]/20 bg-[#03111D]/76 px-2 py-1 text-[10px] font-semibold uppercase tracking-[0.12em] text-[#79F3F4] backdrop-blur">{assets.mode === "full3d" ? "Ambiente PlayCanvas 3D" : "Cenário híbrido otimizado"}</span>
        <span aria-live="polite" className="rounded-xl border border-white/10 bg-[#020B14]/85 px-3 py-2 text-xs leading-5 text-slate-200 backdrop-blur">{interactionHint}</span>
      </figcaption>

      {assets.status === "loading" ? <div className="absolute inset-0 z-20 grid place-items-center bg-[#020B14]/88"><div className="w-56 text-center"><p className="text-sm text-[#A7F4F5]">Preparando o restaurante...</p><Progress value={assets.progress} className="mt-3 h-1.5 bg-white/10" /></div></div> : null}
      {process.env.NODE_ENV !== "production" && assets.status === "ready" ? <div className="absolute right-3 top-3 hidden rounded-lg bg-black/70 px-2 py-1 font-mono text-[10px] text-[#A7F4F5] lg:block">{assets.mode} · {assets.quality} · {assets.loadTimeMs}ms · {assets.fps ?? "..."} FPS · {assets.modeReason}</div> : null}
    </figure>
  );
}
