"use client";

import { useEffect, useState } from "react";
import { motion } from "framer-motion";
import { Footprints, PersonStanding } from "lucide-react";
import { cn } from "@/lib/utils";
import type { CityRoute } from "@/features/mobimedical/gaming/city/city-routes";
import type { CityTravelState } from "@/features/mobimedical/gaming/city/city-travel-controller";

type CityAvatarProps = {
  position: {
    x: number;
    y: number;
  };
  status: CityTravelState;
  reducedMotion: boolean;
  destinationLabel?: string;
  route?: CityRoute;
  className?: string;
};

const statusLabel: Record<CityTravelState, string> = {
  idle: "Consultor pronto",
  preloading: "Preparando rota",
  walking: "Consultor em deslocamento",
  arrived: "Chegada confirmada",
  transitioning: "Abrindo distrito",
};

export function CityAvatar({
  position,
  status,
  reducedMotion,
  destinationLabel,
  route,
  className,
}: CityAvatarProps) {
  const label = status === "idle" || !destinationLabel
    ? statusLabel[status]
    : `${statusLabel[status]}: ${destinationLabel}`;

  const walking = status === "walking" && route;
  const [mobile, setMobile] = useState(false);

  useEffect(() => {
    const query = window.matchMedia("(max-width: 767px)");
    const update = () => setMobile(query.matches);
    update();
    query.addEventListener("change", update);
    return () => query.removeEventListener("change", update);
  }, []);

  const activePoints = walking
    ? (mobile ? route.mobile : route.desktop)
    : [{ ...position, scale: 1, rotation: 0 }];

  return (
    <motion.div
      aria-hidden="true"
      data-testid="city-avatar"
      data-travel-state={status}
      className={cn("pointer-events-none absolute z-20 -translate-x-1/2 -translate-y-[88%]", className)}
      style={{ left: `${position.x}%`, top: `${position.y}%` }}
      animate={reducedMotion ? undefined : {
        left: activePoints.map((point) => `${point.x}%`),
        top: activePoints.map((point) => `${point.y}%`),
        scale: activePoints.map((point) => point.scale ?? 1),
      }}
      transition={reducedMotion ? undefined : walking
        ? { duration: route.durationMs / 1000, ease: "easeInOut", times: activePoints.map((_, index) => index / (activePoints.length - 1)) }
        : { duration: 1.5, repeat: Infinity, ease: "easeInOut" }}
    >
      <motion.div
        className="absolute left-1/2 top-1/2 size-16 -translate-x-1/2 -translate-y-1/2 rounded-full bg-[#31C8CE]/20 blur-2xl"
        animate={reducedMotion ? undefined : status === "walking" ? { scale: [0.92, 1.1, 0.92] } : { scale: [0.96, 1.04, 0.96] }}
        transition={reducedMotion ? undefined : { duration: 1.2, repeat: Infinity, ease: "easeInOut" }}
      />
      <div className="relative flex flex-col items-center gap-2">
        <motion.div
          className="relative grid size-12 place-items-center rounded-full border border-[#79F3F4]/50 bg-[#03111D]/90 text-white shadow-[0_18px_44px_rgba(0,0,0,0.45)]"
          animate={reducedMotion ? undefined : { rotate: activePoints.map((point) => point.rotation ?? 0) }}
          transition={reducedMotion ? undefined : walking
            ? { duration: route.durationMs / 1000, ease: "easeInOut", times: activePoints.map((_, index) => index / (activePoints.length - 1)) }
            : { duration: 0.2 }}
        >
          <PersonStanding className="size-7 text-[#DDFBFB]" aria-hidden="true" />
          {status === "walking" ? <Footprints className="absolute -right-1 -top-1 size-4 text-[#FFB620]" /> : null}
        </motion.div>
        {status === "idle" || status === "arrived" ? (
          <div className="rounded-full border border-white/10 bg-[#03111D]/88 px-2.5 py-1 text-[10px] font-semibold uppercase tracking-[0.14em] text-[#DDFBFB] shadow-lg">
            {label}
          </div>
        ) : null}
      </div>
    </motion.div>
  );
}
