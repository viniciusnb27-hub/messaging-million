"use client";

import { startTransition, useCallback, useEffect, useRef, useState } from "react";
import { useRouter } from "next/navigation";
import { loadGameAssetManifest, preloadImage, resolveGameAssetUrl } from "@/features/mobimedical/gaming/asset-loader";
import type { CitySceneHotspot } from "@/features/mobimedical/gaming/city/city-scene-schema";
import type { CitySurface } from "@/features/mobimedical/gaming/city/city-routes";
import { getCityRouteHref } from "@/features/mobimedical/gaming/city/city-routes";

export type CityTravelState =
  | "idle"
  | "preloading"
  | "walking"
  | "arrived"
  | "transitioning";

type UseCityTravelControllerOptions = {
  reducedMotion: boolean;
};

async function preloadRestaurantScene(signal?: AbortSignal) {
  const manifest = await loadGameAssetManifest(signal);
  const restaurant = manifest.scenes.restaurant.hybrid;
  const preferredAsset = typeof window !== "undefined" && window.matchMedia("(max-width: 767px)").matches
    ? restaurant.mobileBackground
    : restaurant.desktopBackground;

  await preloadImage(resolveGameAssetUrl(manifest, preferredAsset), signal);
}

export function useCityTravelController({ reducedMotion }: UseCityTravelControllerOptions) {
  const router = useRouter();
  const timeoutsRef = useRef<number[]>([]);
  const abortRef = useRef<AbortController | null>(null);
  const preloadedIdsRef = useRef<Set<string>>(new Set());
  const [travelState, setTravelState] = useState<CityTravelState>("idle");
  const [activeHotspotId, setActiveHotspotId] = useState<string | null>(null);

  const clearScheduledWork = useCallback(() => {
    for (const timeoutId of timeoutsRef.current) window.clearTimeout(timeoutId);
    timeoutsRef.current = [];
  }, []);

  const abortPreload = useCallback(() => {
    abortRef.current?.abort();
    abortRef.current = null;
  }, []);

  useEffect(() => () => {
    clearScheduledWork();
    abortPreload();
  }, [abortPreload, clearScheduledWork]);

  const prefetchHotspot = useCallback(async (hotspot: CitySceneHotspot) => {
    if (!hotspot.available) return;

    router.prefetch(hotspot.route.prefetchHref);
    if (hotspot.id !== "restaurants" || preloadedIdsRef.current.has(hotspot.id)) return;

    abortPreload();
    const controller = new AbortController();
    abortRef.current = controller;

    try {
      await preloadRestaurantScene(controller.signal);
      preloadedIdsRef.current.add(hotspot.id);
    } catch (error) {
      if (!(error instanceof DOMException && error.name === "AbortError")) {
        return;
      }
    } finally {
      if (abortRef.current === controller) abortRef.current = null;
    }
  }, [abortPreload, router]);

  const travelTo = useCallback(async (hotspot: CitySceneHotspot, surface: CitySurface) => {
    if (!hotspot.available || travelState !== "idle") return;

    clearScheduledWork();
    setActiveHotspotId(hotspot.id);
    setTravelState("preloading");

    await prefetchHotspot(hotspot);

    const href = getCityRouteHref(hotspot.route, surface);
    const navigate = () => {
      setTravelState("transitioning");
      startTransition(() => {
        router.push(href, { scroll: false });
      });
    };

    if (reducedMotion) {
      timeoutsRef.current.push(window.setTimeout(navigate, 120));
      return;
    }

    setTravelState("walking");
    const arrivalDelay = Math.max(500, hotspot.route.durationMs);
    timeoutsRef.current.push(window.setTimeout(() => setTravelState("arrived"), arrivalDelay));
    timeoutsRef.current.push(window.setTimeout(navigate, arrivalDelay + 320));
  }, [clearScheduledWork, prefetchHotspot, reducedMotion, router, travelState]);

  return {
    activeHotspotId,
    isBusy: travelState !== "idle",
    prefetchHotspot,
    travelState,
    travelTo,
  };
}
