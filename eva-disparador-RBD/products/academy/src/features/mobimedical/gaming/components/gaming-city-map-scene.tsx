"use client";

import Link from "next/link";
import { useEffect, useMemo } from "react";
import { useReducedMotion } from "framer-motion";
import { ArrowLeft, ArrowRight, CheckCircle2, Circle, Gamepad2, House, ListChecks, Sparkles, Trophy, User, Utensils } from "lucide-react";
import { Badge } from "@/components/ui/badge";
import { Button } from "@/components/ui/button";
import { Progress } from "@/components/ui/progress";
import { CityAvatar } from "@/features/mobimedical/gaming/city/city-avatar";
import { CityParallaxLayers } from "@/features/mobimedical/gaming/city/city-parallax-layers";
import { createCityRoutes, getCurrentCitySurface } from "@/features/mobimedical/gaming/city/city-routes";
import { buildCitySceneModel, type CitySceneHotspot } from "@/features/mobimedical/gaming/city/city-scene-schema";
import { CityTransition } from "@/features/mobimedical/gaming/city/city-transition";
import { useCityTravelController, type CityTravelState } from "@/features/mobimedical/gaming/city/city-travel-controller";
import { kitchenMissionExternalId } from "@/features/mobimedical/gaming/mission-definition";
import type { GamingHubData } from "@/features/mobimedical/gaming/types";
import { useGameSceneAssets } from "@/features/mobimedical/gaming/use-game-scene-assets";

function travelButtonLabel(status: CityTravelState, defaultLabel: string) {
  if (status === "preloading") return "Preparando restaurante";
  if (status === "walking") return "Caminhando pela cidade";
  if (status === "arrived") return "Chegada confirmada";
  if (status === "transitioning") return "Abrindo briefing";
  return defaultLabel;
}

function DistrictHotspot({
  hotspot,
  busy,
  active,
  onPrefetch,
  onTravel,
}: {
  hotspot: CitySceneHotspot;
  busy: boolean;
  active: boolean;
  onPrefetch: (hotspot: CitySceneHotspot) => void;
  onTravel: (hotspot: CitySceneHotspot) => void;
}) {
  if (!hotspot.available) return null;

  return (
    <button
      type="button"
      aria-label={hotspot.ctaLabel}
      aria-describedby="city-travel-status"
      disabled={busy}
      onMouseEnter={() => onPrefetch(hotspot)}
      onFocus={() => onPrefetch(hotspot)}
      onClick={() => onTravel(hotspot)}
      className="group absolute hidden -translate-x-1/2 -translate-y-1/2 rounded-full focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-white/80 disabled:cursor-progress md:grid"
      style={{ left: `${hotspot.x}%`, top: `${hotspot.y}%` }}
    >
      <span className="grid size-16 place-items-center rounded-full border border-transparent transition group-hover:border-[#79F3F4]/70 group-hover:bg-[#00A5BD]/10 group-focus-visible:border-[#79F3F4] group-focus-visible:bg-[#00A5BD]/15 group-disabled:border-[#79F3F4]/35 group-disabled:bg-[#00A5BD]/12">
        <span className={`size-2 rounded-full transition ${active ? "bg-[#79F3F4] shadow-[0_0_20px_rgba(49,200,206,0.75)]" : "bg-[#79F3F4]/0 shadow-[0_0_20px_rgba(49,200,206,0)] group-hover:bg-[#79F3F4] group-hover:shadow-[0_0_20px_rgba(49,200,206,0.75)] group-focus-visible:bg-[#79F3F4] group-focus-visible:shadow-[0_0_20px_rgba(49,200,206,0.75)]"}`} />
      </span>
    </button>
  );
}

export function GamingCityMapScene({ data }: { data: GamingHubData }) {
  const prefersReducedMotion = useReducedMotion() ?? false;
  const assets = useGameSceneAssets({ scene: "city", qualityPreference: data.profile.qualityPreference });
  const mission = data.missions[0];
  const activeSession = data.recentSessions.find((session) => session.status === "in_progress");
  const progress = mission?.completed ? 100 : activeSession ? 33 : 0;
  const cityRoutes = useMemo(
    () => createCityRoutes(mission?.externalId ?? kitchenMissionExternalId),
    [mission?.externalId]
  );
  const scene = useMemo(
    () => assets.manifest ? buildCitySceneModel(assets.manifest, mission?.externalId ?? kitchenMissionExternalId) : null,
    [assets.manifest, mission?.externalId]
  );
  const {
    activeHotspotId,
    isBusy,
    prefetchHotspot,
    travelState,
    travelTo,
  } = useCityTravelController({ reducedMotion: prefersReducedMotion });
  const restaurantHotspot = scene?.hotspots.find((hotspot) => hotspot.id === "restaurants") ?? null;
  const currentHotspot = scene?.hotspots.find((hotspot) => hotspot.id === activeHotspotId) ?? restaurantHotspot ?? null;
  const avatarPosition = scene
    ? travelState === "idle" || travelState === "preloading" || travelState === "walking" || !currentHotspot
      ? scene.initialAvatarPosition
      : { x: currentHotspot.x, y: currentHotspot.y }
    : null;
  const missionEntryLabel = activeSession ? "Continuar missão" : "Entrar na missão";
  const travelLabel = travelButtonLabel(travelState, missionEntryLabel);

  useEffect(() => {
    if (restaurantHotspot?.available) void prefetchHotspot(restaurantHotspot);
  }, [prefetchHotspot, restaurantHotspot]);

  if (assets.status === "error") {
    return (
      <div className="grid min-h-[70svh] place-items-center rounded-[24px] border border-white/10 bg-[#03111D] p-8 text-center">
        <div>
          <p className="font-semibold text-white">Mapa visual indisponível</p>
          <p className="mt-2 text-sm text-slate-400">Acesse a missão diretamente enquanto o cenário é recuperado.</p>
          <Button asChild className="mt-5 rounded-2xl">
            <Link href={cityRoutes.restaurants.normalizedHref}>Abrir missão</Link>
          </Button>
        </div>
      </div>
    );
  }

  return (
    <CityParallaxLayers scene={scene} reducedMotion={prefersReducedMotion} travelState={travelState}>
      <div className="absolute inset-x-3 top-3 z-10 flex items-center justify-between gap-3 sm:inset-x-5 sm:top-5">
        <Button asChild variant="outline" size="sm" className="rounded-xl border-[#31C8CE]/30 bg-[#03111D]/82 text-white backdrop-blur">
          <Link href="/app/gaming"><ArrowLeft className="size-4" />Central</Link>
        </Button>
        <div className="flex items-center gap-2">
          <Badge variant="outline" className="border-[#31C8CE]/35 bg-[#03111D]/82 text-[#A7F4F5] backdrop-blur">
            <Sparkles className="size-3" />{data.totalXp} XP
          </Badge>
          <Badge variant="outline" className="hidden border-white/15 bg-[#03111D]/82 text-slate-200 backdrop-blur sm:inline-flex">
            {data.profile.careerTitle}
          </Badge>
        </div>
      </div>

      {scene?.hotspots.map((hotspot) => (
        <DistrictHotspot
          key={hotspot.id}
          hotspot={hotspot}
          busy={isBusy}
          active={activeHotspotId === hotspot.id}
          onPrefetch={(target) => { void prefetchHotspot(target); }}
          onTravel={(target) => { void travelTo(target, getCurrentCitySurface()); }}
        />
      ))}

      {avatarPosition ? (
        <CityAvatar
          position={avatarPosition}
          status={travelState}
          reducedMotion={prefersReducedMotion}
          destinationLabel={currentHotspot?.label}
          route={currentHotspot?.route}
        />
      ) : null}

      <div className="absolute left-1/2 top-[54%] z-10 -translate-x-1/2 md:hidden">
        <Button
          type="button"
          variant="outline"
          disabled={!restaurantHotspot?.available || isBusy}
          aria-label={restaurantHotspot?.ctaLabel ?? "Entrar no distrito Restaurantes"}
          aria-describedby="city-travel-status"
          onMouseEnter={() => { if (restaurantHotspot) void prefetchHotspot(restaurantHotspot); }}
          onFocus={() => { if (restaurantHotspot) void prefetchHotspot(restaurantHotspot); }}
          onClick={() => { if (restaurantHotspot) void travelTo(restaurantHotspot, getCurrentCitySurface()); }}
          className="flex min-h-12 items-center gap-2 rounded-2xl border border-[#31C8CE]/70 bg-[#03111D]/90 px-3 py-2 text-white shadow-xl backdrop-blur"
        >
          <span className="grid size-9 place-items-center rounded-full border border-[#31C8CE] bg-[#00A5BD]/20">
            <Utensils className="size-5 text-[#79F3F4]" />
          </span>
          <span>
            <span className="block text-sm font-semibold">Restaurantes</span>
            <span className="block text-[10px] text-[#FFB620]">{travelLabel}</span>
          </span>
        </Button>
      </div>

      <aside className="absolute inset-x-3 bottom-20 z-10 rounded-[20px] border border-[#31C8CE]/25 bg-[#03111D]/90 p-4 shadow-[0_24px_70px_rgba(0,0,0,0.48)] backdrop-blur-xl sm:bottom-auto sm:left-5 sm:right-auto sm:top-24 sm:w-[360px] sm:p-6">
        <div className="flex items-center justify-between gap-3">
          <p className="text-[11px] font-semibold uppercase tracking-[0.16em] text-[#79F3F4]">Missão atual</p>
          <Badge variant="outline" className="border-white/15 text-slate-300">
            {mission?.completed ? "Concluída" : "Restaurantes"}
          </Badge>
        </div>
        <h1 className="mt-2 text-xl font-semibold text-white sm:text-2xl">{mission?.title ?? "A cozinha não pode parar"}</h1>
        <p className="mt-2 hidden text-sm leading-6 text-slate-300 sm:block">
          Entenda a operação do Sabor & Brasa, diagnostique antes de oferecer e conquiste confiança.
        </p>
        <div className="mt-4">
          <div className="flex justify-between text-xs text-slate-300">
            <span>Progresso da missão</span>
            <span className="text-[#79F3F4]">{progress}%</span>
          </div>
          <Progress value={progress} className="mt-2 h-2 bg-white/10" />
        </div>
        <div className="mt-5 hidden border-t border-white/10 pt-4 sm:block">
          <p className="text-[11px] font-semibold uppercase tracking-[0.16em] text-[#79F3F4]">Objetivos</p>
          <div className="mt-3 grid gap-3 text-sm text-slate-300">
            {[
              { label: "Converse com Marina sobre a operação", done: Boolean(activeSession) || Boolean(mission?.completed) },
              { label: "Identifique os principais gargalos", done: Boolean(mission?.completed) },
              { label: "Conduza para um próximo passo seguro", done: Boolean(mission?.completed) },
            ].map((objective) => (
              <div key={objective.label} className="flex items-start gap-2.5">
                {objective.done ? <CheckCircle2 className="mt-0.5 size-4 shrink-0 text-[#22C55E]" /> : <Circle className="mt-0.5 size-4 shrink-0 text-slate-500" />}
                <span className="leading-5">{objective.label}</span>
              </div>
            ))}
          </div>
        </div>
        <Button
          type="button"
          disabled={!restaurantHotspot?.available || isBusy}
          aria-describedby="city-travel-status"
          onMouseEnter={() => { if (restaurantHotspot) void prefetchHotspot(restaurantHotspot); }}
          onFocus={() => { if (restaurantHotspot) void prefetchHotspot(restaurantHotspot); }}
          onClick={() => { if (restaurantHotspot) void travelTo(restaurantHotspot, getCurrentCitySurface()); }}
          className="mt-4 h-11 w-full rounded-2xl sm:hidden"
        >
          {travelLabel}
        </Button>
      </aside>

      <nav className="absolute bottom-6 left-1/2 z-20 hidden w-[min(42rem,48vw)] -translate-x-1/2 grid-cols-5 rounded-[20px] border border-[#31C8CE]/20 bg-[#03111D]/90 px-2 py-2 shadow-2xl backdrop-blur-xl md:grid" aria-label="Navegação do jogo">
        {[
          { href: "/app/gaming", label: "Central", icon: House },
          { href: "/app/gaming/missoes", label: "Missões", icon: ListChecks },
          { href: "/app/gaming/arena", label: "Arena", icon: Gamepad2 },
          { href: "/app/gaming/liga", label: "Ranking", icon: Trophy },
          { href: "/app/profile", label: "Perfil", icon: User },
        ].map(({ href, label, icon: Icon }, index) => (
          <Link key={href} href={href} className={`flex min-h-14 flex-col items-center justify-center gap-1 border-r border-white/8 px-2 text-xs transition hover:bg-white/[0.05] focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-inset focus-visible:ring-[#79F3F4] ${index === 0 ? "text-[#79F3F4]" : "text-slate-400"} ${index === 4 ? "border-r-0" : ""}`}>
            <Icon className="size-5" />{label}
          </Link>
        ))}
      </nav>

      <Button
        type="button"
        disabled={!restaurantHotspot?.available || isBusy}
        onMouseEnter={() => { if (restaurantHotspot) void prefetchHotspot(restaurantHotspot); }}
        onFocus={() => { if (restaurantHotspot) void prefetchHotspot(restaurantHotspot); }}
        onClick={() => { if (restaurantHotspot) void travelTo(restaurantHotspot, getCurrentCitySurface()); }}
        className="absolute bottom-6 right-6 z-20 hidden h-16 min-w-56 rounded-2xl bg-[#22C6D5] px-6 text-base font-semibold text-[#021018] shadow-[0_0_30px_rgba(34,198,213,0.35)] hover:bg-[#54D7DE] md:flex"
      >
        <Utensils className="size-5" />{travelLabel}<ArrowRight className="size-5" />
      </Button>

      <CityTransition
        status={travelState}
        destinationLabel={currentHotspot?.label}
        reducedMotion={prefersReducedMotion}
      />

      {assets.status === "loading" ? (
        <div className="absolute inset-0 z-20 grid place-items-center bg-[#020A12]/88">
          <div className="w-56 text-center">
            <p className="text-sm text-[#A7F4F5]">Preparando a cidade...</p>
            <Progress value={assets.progress} className="mt-3 h-1.5 bg-white/10" />
          </div>
        </div>
      ) : null}
      {process.env.NODE_ENV !== "production" && assets.status === "ready" ? (
        <div className="absolute bottom-3 right-3 hidden rounded-lg bg-black/70 px-2 py-1 font-mono text-[10px] text-[#A7F4F5] lg:block">
          {assets.mode} · {assets.quality} · {assets.loadTimeMs}ms · {assets.fps ?? "..."} FPS · {assets.modeReason}
        </div>
      ) : null}
    </CityParallaxLayers>
  );
}
