import type { GameRenderMode } from "@/features/mobimedical/gaming/asset-manifest-schema";
import type { RuntimeQualityProfile } from "@/features/mobimedical/gaming/quality-manager";
import type { CameraPresetId as RuntimeCameraPresetId } from "./camera/presets";
import type { NavigationStrategy, Vector3 } from "./navigation/types";
import type { RuntimeProfilerSnapshot } from "./runtime-profiler";
import type { RuntimeSceneId } from "./asset-registry";

export type CameraPresetId =
  | "explorationDesktop"
  | "explorationMobile"
  | "approachTarget"
  | "dialogueTwoShot"
  | "dialogueSellerShoulder"
  | "dialogueNpcShoulder"
  | "clueInspection"
  | "reactionCloseup";

export type SceneVisualCommand =
  | { type: "focusNpc"; npcId: string }
  | { type: "npcReaction"; npcId: string; reaction: "positive" | "concerned" | "defensive" | "neutral" }
  | { type: "speaker"; speaker: "seller" | "npc" }
  | { type: "inspectClue"; clueId: string }
  | { type: "exitDialogue" }
  | { type: "setCamera"; preset: CameraPresetId };

export type SceneEvent =
  | { type: "interactionSelected"; interactionId: string }
  | { type: "clueInspected"; clueId: string }
  | { type: "npcApproached"; npcId: string }
  | { type: "playerArrived"; targetId: string }
  | { type: "sceneReady"; metrics: RuntimeProfilerSnapshot }
  | { type: "sceneError"; code: string };

export type GamingRuntimeEventMap = {
  "scene:load-start": {
    sceneId: RuntimeSceneId;
    mode: GameRenderMode;
    quality: RuntimeQualityProfile;
    assetCount: number;
  };
  "scene:load-progress": {
    sceneId: RuntimeSceneId;
    assetId: string;
    loaded: number;
    total: number;
    progress: number;
  };
  "scene:ready": {
    sceneId: RuntimeSceneId;
    mode: GameRenderMode;
    loadTimeMs: number;
    assetCount: number;
  };
  "scene:first-interactive-frame": {
    sceneId: RuntimeSceneId;
    firstInteractiveFrameMs: number;
  };
  "scene:error": {
    sceneId: RuntimeSceneId;
    error: string;
  };
  "navigation:requested": {
    characterId: string;
    from: Vector3;
    goal: Vector3;
    strategy: NavigationStrategy;
    reachable: boolean;
    targetId?: string;
    interactionId?: string;
    queueId?: string;
  };
  "navigation:completed": {
    characterId: string;
    position: Vector3;
    targetId?: string;
    interactionId?: string;
    queueId?: string;
  };
  "character:moved": {
    characterId: string;
    position: Vector3;
    moving: boolean;
  };
  "character:animation": {
    characterId: string;
    animation: string;
  };
  "interaction:queued": {
    queueId: string;
    interactionId: string;
    actorId: string;
    targetId?: string;
  };
  "interaction:started": {
    queueId: string;
    interactionId: string;
    actorId: string;
    targetId?: string;
  };
  "interaction:completed": {
    queueId: string;
    interactionId: string;
    actorId: string;
    outcome: "completed" | "failed" | "cancelled";
    targetId?: string;
  };
  "camera:preset-changed": {
    sceneId: RuntimeSceneId;
    presetId: RuntimeCameraPresetId;
    targetId?: string;
  };
  "overlay:hint": {
    message: string | null;
    emphasis?: "info" | "warning" | "success";
  };
  "profiler:updated": RuntimeProfilerSnapshot;
  "scene:command": SceneVisualCommand;
  "scene:event": SceneEvent;
};

type EventHandler<TPayload> = (payload: TPayload) => void;

export interface RuntimeEventBus<TEvents extends Record<string, unknown>> {
  on<TKey extends keyof TEvents>(eventName: TKey, handler: EventHandler<TEvents[TKey]>): () => void;
  once<TKey extends keyof TEvents>(eventName: TKey, handler: EventHandler<TEvents[TKey]>): () => void;
  off<TKey extends keyof TEvents>(eventName: TKey, handler: EventHandler<TEvents[TKey]>): void;
  emit<TKey extends keyof TEvents>(eventName: TKey, payload: TEvents[TKey]): void;
  clear(): void;
  listenerCount<TKey extends keyof TEvents>(eventName: TKey): number;
}

export function createRuntimeEventBus<TEvents extends Record<string, unknown>>(): RuntimeEventBus<TEvents> {
  const listeners = new Map<keyof TEvents, Set<EventHandler<TEvents[keyof TEvents]>>>();

  const on: RuntimeEventBus<TEvents>["on"] = (eventName, handler) => {
    const handlers = listeners.get(eventName) ?? new Set<EventHandler<TEvents[keyof TEvents]>>();
    handlers.add(handler as EventHandler<TEvents[keyof TEvents]>);
    listeners.set(eventName, handlers);
    return () => off(eventName, handler);
  };

  const once: RuntimeEventBus<TEvents>["once"] = (eventName, handler) => {
    const unsubscribe = on(eventName, (payload) => {
      unsubscribe();
      handler(payload);
    });
    return unsubscribe;
  };

  const off: RuntimeEventBus<TEvents>["off"] = (eventName, handler) => {
    const handlers = listeners.get(eventName);
    if (!handlers) return;
    handlers.delete(handler as EventHandler<TEvents[keyof TEvents]>);
    if (handlers.size === 0) listeners.delete(eventName);
  };

  const emit: RuntimeEventBus<TEvents>["emit"] = (eventName, payload) => {
    const handlers = listeners.get(eventName);
    if (!handlers) return;
    handlers.forEach((handler) => handler(payload as TEvents[keyof TEvents]));
  };

  return {
    on,
    once,
    off,
    emit,
    clear() {
      listeners.clear();
    },
    listenerCount(eventName) {
      return listeners.get(eventName)?.size ?? 0;
    },
  };
}
