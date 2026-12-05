"use client";

import { useEffect, useRef, useState } from "react";
import { Footprints, MessageSquareText } from "lucide-react";
import type { GameAssetManifest } from "@/features/mobimedical/gaming/asset-manifest-schema";
import { WorldInteractionMenu } from "@/features/mobimedical/gaming/components/world-interaction-menu";
import { createRestaurantPlayCanvasEngineAdapter, type PlayCanvasRuntimeAsset, type RestaurantRuntimeScene, type RestaurantSceneSnapshot } from "@/features/mobimedical/gaming/runtime/playcanvas-engine-adapter";
import { createOverlayBridge } from "@/features/mobimedical/gaming/runtime/overlay/bridge";
import { createOverlayStore, type OverlayState } from "@/features/mobimedical/gaming/runtime/overlay/store";
import { PlayCanvasRuntime } from "@/features/mobimedical/gaming/runtime/playcanvas-runtime";
import { createRuntimeEventBus, type GamingRuntimeEventMap, type SceneVisualCommand } from "@/features/mobimedical/gaming/runtime/runtime-events";
import type { RuntimeQualityProfile } from "@/features/mobimedical/gaming/quality-manager";
import { cn } from "@/lib/utils";

type PlayCanvasApplication = import("playcanvas").Application;

type RestaurantPlayCanvasSceneProps = {
  manifest: GameAssetManifest;
  quality: RuntimeQualityProfile;
  reducedMotion: boolean;
  onNpcApproach: () => void;
  onClueDiscovered: (clueId: string) => void;
  onFirstInteractiveFrame?: (firstInteractiveFrameMs: number) => void;
  visualCommand?: SceneVisualCommand | null;
  onError: () => void;
};

const emptySnapshot: RestaurantSceneSnapshot = {
  cameraPresetId: "follow",
  nearMarina: false,
  queueSize: 0,
  firstInteractiveFrameMs: undefined,
  debugPrototype: false,
  moving: false,
  menuActions: [],
  showConversationAction: false,
};

const initialOverlayState: OverlayState = {
  loading: {
    active: true,
    progress: 0,
  },
  hint: {
    message: "Clique ou toque no piso para mover. Use Marina e as pistas como próxima ação.",
    emphasis: "info",
  },
  interaction: {
    active: false,
  },
};

export function RestaurantPlayCanvasScene({
  manifest,
  quality,
  reducedMotion,
  onNpcApproach,
  onClueDiscovered,
  onFirstInteractiveFrame,
  visualCommand,
  onError,
}: RestaurantPlayCanvasSceneProps) {
  const canvasRef = useRef<HTMLCanvasElement | null>(null);
  const sceneRef = useRef<RestaurantRuntimeScene | null>(null);
  const onNpcApproachRef = useRef(onNpcApproach);
  const onClueDiscoveredRef = useRef(onClueDiscovered);
  const onFirstInteractiveFrameRef = useRef(onFirstInteractiveFrame);
  const onErrorRef = useRef(onError);
  const [overlayState, setOverlayState] = useState<OverlayState>(initialOverlayState);
  const [snapshot, setSnapshot] = useState<RestaurantSceneSnapshot>(emptySnapshot);
  const [loadStage, setLoadStage] = useState("engine");

  useEffect(() => {
    onNpcApproachRef.current = onNpcApproach;
    onClueDiscoveredRef.current = onClueDiscovered;
    onFirstInteractiveFrameRef.current = onFirstInteractiveFrame;
    onErrorRef.current = onError;
  }, [onClueDiscovered, onError, onFirstInteractiveFrame, onNpcApproach]);

  useEffect(() => {
    if (visualCommand) sceneRef.current?.applyVisualCommand(visualCommand);
  }, [visualCommand]);

  useEffect(() => {
    const canvas = canvasRef.current;
    if (!canvas) return;
    const targetCanvas: HTMLCanvasElement = canvas;

    const events = createRuntimeEventBus<GamingRuntimeEventMap>();
    const overlayStore = createOverlayStore(initialOverlayState);
    const overlayBridge = createOverlayBridge(events, overlayStore);
    const unsubscribeOverlay = overlayStore.subscribe((nextState) => setOverlayState(nextState));
    setOverlayState(overlayStore.getState());
    setSnapshot(emptySnapshot);
    setLoadStage("engine");

    let disposed = false;
    let resizeObserver: ResizeObserver | null = null;
    let snapshotUnsubscribe: (() => void) | null = null;
    let runtime: PlayCanvasRuntime<PlayCanvasApplication, PlayCanvasRuntimeAsset, RestaurantRuntimeScene> | null = null;

    const stageDisposers = [
      events.on("scene:load-start", () => setLoadStage("assets")),
      events.on("scene:ready", () => setLoadStage("ready")),
      events.on("scene:first-interactive-frame", ({ firstInteractiveFrameMs }) => {
        onFirstInteractiveFrameRef.current?.(firstInteractiveFrameMs);
      }),
      events.on("scene:error", () => setLoadStage("error")),
    ];

    async function boot() {
      try {
        const pc = await import("playcanvas");
        if (disposed) return;

        const engine = createRestaurantPlayCanvasEngineAdapter({
          pc,
          reducedMotion,
          events,
          onMarinaReady: () => onNpcApproachRef.current(),
          onClueDiscovered: (clueId) => onClueDiscoveredRef.current(clueId),
        });

        const nextRuntime = new PlayCanvasRuntime(engine, { events });
        runtime = nextRuntime;
        const app = nextRuntime.bootstrap(targetCanvas, quality);

        resizeObserver = new ResizeObserver(([entry]) => {
          const width = Math.max(1, Math.floor(entry.contentRect.width));
          const height = Math.max(1, Math.floor(entry.contentRect.height));
          app.resizeCanvas(width, height);
        });
        resizeObserver.observe(targetCanvas);

        const result = await nextRuntime.loadScene({
          manifest,
          sceneId: "restaurant",
          quality,
          surface: targetCanvas.clientWidth < 768 ? "mobile" : "desktop",
        });
        if (disposed) return;

        sceneRef.current = result.scene;
        snapshotUnsubscribe = result.scene.subscribe((nextSnapshot) => setSnapshot(nextSnapshot));
      } catch (error) {
        console.error("[game:restaurant-runtime]", error);
        if (!disposed) {
          setLoadStage("error");
          onErrorRef.current();
        }
      }
    }

    void boot();

    return () => {
      disposed = true;
      snapshotUnsubscribe?.();
      sceneRef.current?.destroy();
      sceneRef.current = null;
      resizeObserver?.disconnect();
      runtime?.dispose();
      overlayBridge.dispose();
      unsubscribeOverlay();
      stageDisposers.forEach((disposeStage) => disposeStage());
    };
  }, [manifest, quality, reducedMotion]);

  const progress = overlayState.loading.progress;
  const hint = overlayState.hint.message ?? "Clique ou toque no piso para mover.";
  const conversationHintVisible = !snapshot.nearMarina && loadStage === "ready";

  return (
    <div
      className="absolute inset-0 bg-[#020B14]"
      data-testid="restaurant-playcanvas-scene"
      data-load-progress={progress}
      data-load-stage={loadStage}
    >
      <canvas
        ref={canvasRef}
        className="block size-full touch-none"
        aria-label="Restaurante 3D navegável"
        onPointerUp={(event) => {
          const scene = sceneRef.current;
          if (!scene || loadStage !== "ready") return;
          void scene.requestGroundMoveFromCanvasPoint({
            clientX: event.clientX,
            clientY: event.clientY,
            rect: event.currentTarget.getBoundingClientRect(),
          });
        }}
      />

      {progress < 100 ? (
        <div className="absolute inset-0 grid place-items-center bg-[#020B14]/92">
          <div className="w-64 text-center">
            <p className="text-sm font-medium text-[#A7F4F5]">Montando o runtime 3D do restaurante...</p>
            <div className="mt-3 h-1.5 overflow-hidden rounded-full bg-white/10">
              <div className="h-full bg-[#31C8CE] transition-[width]" style={{ width: `${progress}%` }} />
            </div>
            <p className="mt-2 text-xs text-slate-400">{progress}%</p>
          </div>
        </div>
      ) : null}

      <div className="pointer-events-none absolute inset-0 bg-[linear-gradient(180deg,rgba(1,8,14,0.12),transparent_42%,rgba(1,8,14,0.42))]" />

      {loadStage === "ready" ? (
        <>
          <div className="pointer-events-none absolute left-1/2 top-[11%] z-20 -translate-x-1/2 rounded-md bg-black/34 px-3 py-1 text-center text-xs font-semibold tracking-[0.18em] text-[#FFF7E6] drop-shadow-[0_3px_12px_rgba(0,0,0,0.95)] backdrop-blur-[2px] sm:text-sm">
            SABOR &amp; BRASA
          </div>

          <WorldInteractionMenu
            actions={snapshot.menuActions}
            disabled={overlayState.loading.active}
            onAction={(targetId) => { void sceneRef.current?.queueTarget(targetId); }}
            showConversationAction={snapshot.showConversationAction}
            onConversation={() => { sceneRef.current?.confirmConversation(); }}
          />
        </>
      ) : null}

      <div className="absolute left-3 right-3 top-3 z-20 flex flex-col gap-2 sm:left-4 sm:right-auto sm:max-w-md">
        <span className="w-fit rounded-lg border border-[#31C8CE]/20 bg-[#03111D]/76 px-2 py-1 text-[10px] font-semibold uppercase tracking-[0.12em] text-[#79F3F4] backdrop-blur">
          Ambiente PlayCanvas 3D
        </span>
        <span
          aria-live="polite"
          className={cn(
            "rounded-xl border px-3 py-2 text-xs leading-5 backdrop-blur",
            overlayState.hint.emphasis === "success"
              ? "border-[#22C55E]/25 bg-[#0B1E14]/88 text-[#D6FBE1]"
              : overlayState.hint.emphasis === "warning"
                ? "border-[#F59E0B]/25 bg-[#1E170B]/88 text-[#FDE68A]"
                : "border-white/10 bg-[#020B14]/85 text-slate-200"
          )}
        >
          {hint}
        </span>
      </div>

      {conversationHintVisible ? (
        <div className="pointer-events-none absolute left-1/2 top-[calc(100%-8.8rem)] z-20 hidden min-h-11 -translate-x-1/2 items-center gap-2 rounded-xl border border-white/12 bg-[#03111D]/84 px-4 py-2 text-sm font-medium text-white shadow-xl backdrop-blur md:flex">
          <MessageSquareText className="size-4 text-[#79F3F4]" />
          Clique no piso para se aproximar ou use a fila de interações.
        </div>
      ) : null}

      <div className="absolute right-3 top-3 hidden rounded-lg border border-white/10 bg-[#03111D]/82 px-3 py-2 text-xs text-slate-200 backdrop-blur md:block">
        Clique ou toque para mover.
        <span className="ml-1 text-[#79F3F4]">WASD opcional</span>
      </div>

      {process.env.NODE_ENV !== "production" && loadStage === "ready" ? (
        <div className="absolute right-3 top-16 z-30 hidden rounded-lg bg-black/70 px-2 py-1 font-mono text-[10px] text-[#A7F4F5] lg:block">
          {snapshot.cameraPresetId}
          {" · "}
          firstInteractiveFrame={snapshot.firstInteractiveFrameMs ?? "..."}ms
          {" · "}
          queue={snapshot.queueSize}
          {snapshot.debugPrototype ? " · debug-prototype" : ""}
        </div>
      ) : null}

      {snapshot.moving ? (
        <div className="pointer-events-none absolute bottom-28 left-1/2 z-20 hidden -translate-x-1/2 items-center gap-2 rounded-xl border border-white/12 bg-[#03111D]/84 px-4 py-2 text-sm font-medium text-white shadow-xl backdrop-blur md:flex">
          <Footprints className="size-4 text-[#79F3F4]" />
          Deslocando até o próximo ponto.
        </div>
      ) : null}
    </div>
  );
}
