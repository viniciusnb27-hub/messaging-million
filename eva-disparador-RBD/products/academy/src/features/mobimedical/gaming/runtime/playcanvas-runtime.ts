import type { GameAssetManifest, GameRenderMode } from "@/features/mobimedical/gaming/asset-manifest-schema";
import type { RuntimeQualityProfile } from "@/features/mobimedical/gaming/quality-manager";
import type { RuntimeAssetDescriptor, RuntimeSceneId } from "./asset-registry";
import { createRuntimeEventBus, type GamingRuntimeEventMap, type RuntimeEventBus } from "./runtime-events";
import { RuntimeProfiler } from "./runtime-profiler";
import { SceneLoader, type SceneLoadRequest, type SceneLoadResult, type SceneRuntimeAdapter } from "./scene-loader";

export interface PlayCanvasApplicationAdapter {
  destroy(): void;
  start?(): void;
  stop?(): void;
}

export interface PlayCanvasSceneAdapter {
  destroy?(): void;
}

export interface PlayCanvasEngineAdapter<TApplication, TAsset, TScene extends PlayCanvasSceneAdapter> {
  createApplication(target: unknown, options: { quality: RuntimeQualityProfile }): TApplication;
  loadAsset(descriptor: RuntimeAssetDescriptor, signal?: AbortSignal): Promise<TAsset>;
  createScene(input: {
    app: TApplication;
    manifest: GameAssetManifest;
    sceneId: RuntimeSceneId;
    mode: GameRenderMode;
    quality: RuntimeQualityProfile;
    assets: ReadonlyMap<string, TAsset>;
  }): Promise<TScene> | TScene;
  destroyScene?(scene: TScene): Promise<void> | void;
}

export class PlayCanvasRuntime<
  TApplication extends PlayCanvasApplicationAdapter,
  TAsset,
  TScene extends PlayCanvasSceneAdapter,
> {
  private readonly engine: PlayCanvasEngineAdapter<TApplication, TAsset, TScene>;
  private readonly events: RuntimeEventBus<GamingRuntimeEventMap>;
  private readonly profiler: RuntimeProfiler;
  private app: TApplication | null = null;
  private activeScene: SceneLoadResult<TAsset, TScene> | null = null;

  constructor(
    engine: PlayCanvasEngineAdapter<TApplication, TAsset, TScene>,
    options: {
      events?: RuntimeEventBus<GamingRuntimeEventMap>;
      profiler?: RuntimeProfiler;
    } = {}
  ) {
    this.engine = engine;
    this.events = options.events ?? createRuntimeEventBus<GamingRuntimeEventMap>();
    this.profiler = options.profiler ?? new RuntimeProfiler();
  }

  getEventBus() {
    return this.events;
  }

  getProfiler() {
    return this.profiler;
  }

  bootstrap(target: unknown, quality: RuntimeQualityProfile) {
    if (this.app) return this.app;
    this.app = this.engine.createApplication(target, { quality });
    this.app.start?.();
    return this.app;
  }

  async loadScene(request: SceneLoadRequest) {
    const app = this.requireApp();
    if (this.activeScene) {
      await this.unloadScene();
    }

    const adapter: SceneRuntimeAdapter<TAsset, TScene> = {
      loadAsset: (descriptor, signal) => this.engine.loadAsset(descriptor, signal),
      mountScene: (input) =>
        this.engine.createScene({
          app,
          manifest: input.manifest,
          sceneId: input.sceneId,
          mode: input.mode,
          quality: input.quality,
          assets: input.assets,
        }),
      unmountScene: async (scene) => {
        if (this.engine.destroyScene) {
          await this.engine.destroyScene(scene);
          return;
        }
        scene.destroy?.();
      },
    };

    const loader = new SceneLoader(adapter, {
      events: this.events,
      profiler: this.profiler,
    });
    const result = await loader.load(request);
    this.activeScene = result;
    return result;
  }

  async unloadScene() {
    if (!this.activeScene) return;
    const scene = this.activeScene.scene;
    if (this.engine.destroyScene) {
      await this.engine.destroyScene(scene);
    } else {
      scene.destroy?.();
    }
    this.activeScene = null;
  }

  dispose() {
    this.activeScene?.scene.destroy?.();
    this.activeScene = null;
    this.app?.stop?.();
    this.app?.destroy();
    this.app = null;
  }

  private requireApp() {
    if (!this.app) {
      throw new Error("PlayCanvas runtime was not bootstrapped.");
    }
    return this.app;
  }
}
