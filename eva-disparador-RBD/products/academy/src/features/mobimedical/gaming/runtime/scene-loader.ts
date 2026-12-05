import type { GameAssetManifest, GameRenderMode } from "@/features/mobimedical/gaming/asset-manifest-schema";
import { selectSceneMode, type RuntimeQualityProfile } from "@/features/mobimedical/gaming/quality-manager";
import { createSceneAssetRegistry, type RuntimeAssetDescriptor, type RuntimeAssetRegistry, type RuntimeSceneId, type RuntimeSurface } from "./asset-registry";
import type { RuntimeEventBus, GamingRuntimeEventMap } from "./runtime-events";
import { RuntimeProfiler } from "./runtime-profiler";

function assertNotAborted(signal?: AbortSignal) {
  if (signal?.aborted) {
    throw new DOMException("Scene loading aborted", "AbortError");
  }
}

export type SceneLoadRequest = {
  manifest: GameAssetManifest;
  sceneId: RuntimeSceneId;
  essentialMode?: boolean;
  quality: RuntimeQualityProfile;
  surface?: RuntimeSurface;
  signal?: AbortSignal;
};

export type SceneMountInput<TAsset> = {
  manifest: GameAssetManifest;
  sceneId: RuntimeSceneId;
  mode: GameRenderMode;
  quality: RuntimeQualityProfile;
  assets: ReadonlyMap<string, TAsset>;
  registry: RuntimeAssetRegistry;
};

export interface SceneRuntimeAdapter<TAsset, TScene> {
  loadAsset(descriptor: RuntimeAssetDescriptor, signal?: AbortSignal): Promise<TAsset>;
  mountScene(input: SceneMountInput<TAsset>): Promise<TScene> | TScene;
  unmountScene?(scene: TScene): Promise<void> | void;
}

export type SceneLoadResult<TAsset, TScene> = {
  scene: TScene;
  assets: ReadonlyMap<string, TAsset>;
  registry: RuntimeAssetRegistry;
  sceneId: RuntimeSceneId;
  mode: GameRenderMode;
  reason: string;
  quality: RuntimeQualityProfile;
  loadTimeMs: number;
};

export class SceneLoader<TAsset, TScene> {
  private readonly adapter: SceneRuntimeAdapter<TAsset, TScene>;
  private readonly events?: RuntimeEventBus<GamingRuntimeEventMap>;
  private readonly profiler: RuntimeProfiler;

  constructor(
    adapter: SceneRuntimeAdapter<TAsset, TScene>,
    options: {
      events?: RuntimeEventBus<GamingRuntimeEventMap>;
      profiler?: RuntimeProfiler;
    } = {}
  ) {
    this.adapter = adapter;
    this.events = options.events;
    this.profiler = options.profiler ?? new RuntimeProfiler();
  }

  async load(request: SceneLoadRequest): Promise<SceneLoadResult<TAsset, TScene>> {
    assertNotAborted(request.signal);

    const selection = selectSceneMode(request.manifest, request.sceneId, request.essentialMode);
    const registry = createSceneAssetRegistry(request.manifest, request.sceneId, selection.mode, {
      quality: request.quality,
      surface: request.surface,
    });
    const descriptors = registry.list();
    const assets = new Map<string, TAsset>();
    const spanName = `scene:${request.sceneId}:load`;
    this.profiler.beginSpan(spanName);

    this.events?.emit("scene:load-start", {
      sceneId: request.sceneId,
      mode: selection.mode,
      quality: request.quality,
      assetCount: descriptors.length,
    });

    try {
      let loadedCount = 0;
      for (const descriptor of descriptors) {
        assertNotAborted(request.signal);
        const loadedAsset = await this.adapter.loadAsset(descriptor, request.signal);
        assets.set(descriptor.id, loadedAsset);
        loadedCount += 1;
        this.events?.emit("scene:load-progress", {
          sceneId: request.sceneId,
          assetId: descriptor.id,
          loaded: loadedCount,
          total: descriptors.length,
          progress: descriptors.length === 0 ? 100 : Math.round((loadedCount / descriptors.length) * 100),
        });
      }

      assertNotAborted(request.signal);
      const scene = await this.adapter.mountScene({
        manifest: request.manifest,
        sceneId: request.sceneId,
        mode: selection.mode,
        quality: request.quality,
        assets,
        registry,
      });
      const loadTimeMs = Math.round(this.profiler.endSpan(spanName));

      this.events?.emit("scene:ready", {
        sceneId: request.sceneId,
        mode: selection.mode,
        loadTimeMs,
        assetCount: descriptors.length,
      });
      this.events?.emit("profiler:updated", this.profiler.snapshot());

      return {
        scene,
        assets,
        registry,
        sceneId: request.sceneId,
        mode: selection.mode,
        reason: selection.reason,
        quality: request.quality,
        loadTimeMs,
      };
    } catch (error) {
      this.profiler.endSpan(spanName);
      const message = error instanceof Error ? error.message : "Unable to load runtime scene.";
      this.events?.emit("scene:error", {
        sceneId: request.sceneId,
        error: message,
      });
      throw error;
    }
  }

  async unload(result: SceneLoadResult<TAsset, TScene>) {
    await this.adapter.unmountScene?.(result.scene);
  }
}
