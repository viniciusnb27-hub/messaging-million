"use client";

import { useCallback, useEffect, useRef, useState } from "react";
import { loadGameAssetManifest, preloadImage, resolveGameAssetUrl } from "@/features/mobimedical/gaming/asset-loader";
import type { GameAssetManifest, GameRenderMode } from "@/features/mobimedical/gaming/asset-manifest-schema";
import { resolveQualityProfile, selectSceneMode, type RuntimeQualityProfile } from "@/features/mobimedical/gaming/quality-manager";
import type { GameProfileSummary } from "@/features/mobimedical/gaming/types";

type SceneAssetState = {
  status: "loading" | "ready" | "error";
  progress: number;
  manifest?: GameAssetManifest;
  mode?: GameRenderMode;
  modeReason?: string;
  quality: RuntimeQualityProfile;
  loadTimeMs?: number;
  fps?: number;
  error?: string;
};

export type SceneLoadMetrics = {
  mode: GameRenderMode;
  quality: RuntimeQualityProfile;
  loadTimeMs: number;
  fallbackReason: string;
  firstInteractiveFrameMs?: number;
};

export function useGameSceneAssets({
  scene,
  essentialMode = false,
  qualityPreference = "auto",
  onReady,
  onError,
}: {
  scene: "city" | "restaurant";
  essentialMode?: boolean;
  qualityPreference?: GameProfileSummary["qualityPreference"];
  onReady?: (metrics: SceneLoadMetrics) => void;
  onError?: () => void;
}) {
  const readyRef = useRef(onReady);
  const errorRef = useRef(onError);
  const runtimeReadyReportedRef = useRef(false);
  const [state, setState] = useState<SceneAssetState>({ status: "loading", progress: 0, quality: "balanced" });

  useEffect(() => {
    readyRef.current = onReady;
    errorRef.current = onError;
  }, [onError, onReady]);

  useEffect(() => {
    const controller = new AbortController();
    runtimeReadyReportedRef.current = false;
    const startedAt = performance.now();
    const quality = resolveQualityProfile(qualityPreference);

    async function prepareScene() {
      try {
        const manifest = await loadGameAssetManifest(controller.signal);
        const selection = selectSceneMode(manifest, scene, essentialMode);
        setState({ status: "loading", progress: 48, quality, manifest, mode: selection.mode, modeReason: selection.reason });
        if (selection.mode === "full3d") {
          setState({ status: "loading", progress: 64, quality, manifest, mode: selection.mode, modeReason: selection.reason });
          return;
        }
        if (selection.mode === "hybrid") {
          const hybrid = manifest.scenes[scene].hybrid;
          const selectedPath = window.matchMedia("(max-width: 767px)").matches
            ? hybrid.mobileBackground
            : hybrid.desktopBackground;
          await preloadImage(resolveGameAssetUrl(manifest, selectedPath), controller.signal);
        }
        if (controller.signal.aborted) return;
        const loadTimeMs = Math.round(performance.now() - startedAt);
        setState({
          status: "ready",
          progress: 100,
          quality,
          manifest,
          mode: selection.mode,
          modeReason: selection.reason,
          loadTimeMs,
        });
        readyRef.current?.({ mode: selection.mode, quality, loadTimeMs, fallbackReason: selection.reason });
      } catch (error) {
        if (controller.signal.aborted) return;
        setState({
          status: "error",
          progress: 100,
          quality,
          error: error instanceof Error ? error.message : "Nao foi possivel carregar a cena.",
          loadTimeMs: Math.round(performance.now() - startedAt),
        });
        errorRef.current?.();
      }
    }

    void prepareScene();
    return () => controller.abort();
  }, [essentialMode, qualityPreference, scene]);

  const reportRuntimeReady = useCallback((firstInteractiveFrameMs: number) => {
    if (state.mode !== "full3d" || !state.manifest || runtimeReadyReportedRef.current) return;
    runtimeReadyReportedRef.current = true;
    setState((current) => ({
      ...current,
      status: "ready",
      progress: 100,
      loadTimeMs: firstInteractiveFrameMs,
    }));
      readyRef.current?.({
        mode: "full3d",
        quality: state.quality,
        loadTimeMs: firstInteractiveFrameMs,
        firstInteractiveFrameMs,
        fallbackReason: state.modeReason ?? "runtime PlayCanvas pronto",
      });
  }, [state.manifest, state.mode, state.modeReason, state.quality]);

  return { ...state, reportRuntimeReady };
}
