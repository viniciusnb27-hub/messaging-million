"use client";

import { useCallback } from "react";
import {
  motion,
  useMotionValue,
  useSpring,
  useTransform,
  type MotionValue,
} from "framer-motion";
import { cn } from "@/lib/utils";
import type { CityScene, CitySceneLayer } from "@/features/mobimedical/gaming/city/city-scene-schema";
import type { CityTravelState } from "@/features/mobimedical/gaming/city/city-travel-controller";

type CityParallaxLayersProps = {
  scene: CityScene | null;
  reducedMotion: boolean;
  travelState: CityTravelState;
  className?: string;
  children?: React.ReactNode;
};

function CityParallaxLayer({
  layer,
  pointerX,
  pointerY,
  reducedMotion,
  travelState,
  isBaseLayer,
}: {
  layer: CitySceneLayer;
  pointerX: MotionValue<number>;
  pointerY: MotionValue<number>;
  reducedMotion: boolean;
  travelState: CityTravelState;
  isBaseLayer: boolean;
}) {
  const x = useTransform(pointerX, (value) => (reducedMotion ? 0 : value * layer.depth));
  const y = useTransform(pointerY, (value) => (reducedMotion ? 0 : value * layer.depth * 0.65));
  const scale = reducedMotion ? 1 : travelState === "walking" ? 1.048 : 1.035;

  return (
    <motion.div
      className={cn("absolute inset-0 will-change-transform", layer.className)}
      style={{ x, y, scale, opacity: layer.opacity }}
    >
      <picture className="absolute inset-0 block size-full">
        <source media="(max-width: 767px)" srcSet={layer.mobileSrc} type="image/avif" />
        <source srcSet={layer.desktopSrc} type="image/avif" />
        <img
          src={layer.fallbackSrc}
          alt={isBaseLayer ? layer.alt : ""}
          aria-hidden={isBaseLayer ? undefined : true}
          className="absolute inset-0 size-full object-cover object-center"
        />
      </picture>
    </motion.div>
  );
}

export function CityParallaxLayers({
  scene,
  reducedMotion,
  travelState,
  className,
  children,
}: CityParallaxLayersProps) {
  const pointerXRaw = useMotionValue(0);
  const pointerYRaw = useMotionValue(0);
  const pointerX = useSpring(pointerXRaw, { stiffness: 86, damping: 20, mass: 0.35 });
  const pointerY = useSpring(pointerYRaw, { stiffness: 86, damping: 20, mass: 0.35 });

  const handlePointerMove = useCallback((event: React.PointerEvent<HTMLElement>) => {
    if (reducedMotion) return;
    const bounds = event.currentTarget.getBoundingClientRect();
    pointerXRaw.set(((event.clientX - bounds.left) / bounds.width - 0.5) * -12);
    pointerYRaw.set(((event.clientY - bounds.top) / bounds.height - 0.5) * -7);
  }, [pointerXRaw, pointerYRaw, reducedMotion]);

  const handlePointerLeave = useCallback(() => {
    pointerXRaw.set(0);
    pointerYRaw.set(0);
  }, [pointerXRaw, pointerYRaw]);

  return (
    <section
      className={cn(
        "fixed inset-0 z-[60] min-h-svh overflow-hidden bg-[#020A12]",
        className
      )}
      aria-label={scene?.ariaLabel ?? "Cidade 2.5D da Operação Cuidado Real"}
      onPointerMove={handlePointerMove}
      onPointerLeave={handlePointerLeave}
    >
      {scene ? scene.layers.map((layer, index) => (
        <CityParallaxLayer
          key={layer.id}
          layer={layer}
          pointerX={pointerX}
          pointerY={pointerY}
          reducedMotion={reducedMotion}
          travelState={travelState}
          isBaseLayer={index === 0}
        />
      )) : <div className="absolute inset-0 bg-[#03111D]" />}
      <div className="pointer-events-none absolute inset-0 bg-[linear-gradient(180deg,rgba(1,9,17,0.16),rgba(1,9,17,0.05)_46%,rgba(1,9,17,0.78))]" />
      <div className="pointer-events-none absolute inset-0 bg-[radial-gradient(circle_at_50%_18%,rgba(49,200,206,0.12),transparent_24rem)]" />
      <div className="pointer-events-none absolute inset-0 shadow-[inset_0_0_120px_rgba(0,7,14,0.78)]" />
      {children}
    </section>
  );
}
