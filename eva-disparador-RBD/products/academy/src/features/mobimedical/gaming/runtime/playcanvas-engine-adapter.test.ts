import { describe, expect, it } from "vitest";
import type { GameAssetManifest } from "@/features/mobimedical/gaming/asset-manifest-schema";
import { RestaurantRuntimeController, createRestaurantRuntimeDefinition } from "./playcanvas-engine-adapter";
import { createRuntimeEventBus, type GamingRuntimeEventMap } from "./runtime-events";

function createManifest(): GameAssetManifest {
  return {
    version: 3,
    visualTarget: "cinematic-web-realism",
    cdnBaseUrl: "",
    references: {
      cityDesktop: "/city.png",
      restaurantDesktop: "/restaurant.png",
    },
    scenes: {
      city: {
        preferredMode: "hybrid",
        full3d: {
          available: false,
          status: "placeholder",
          model: null,
          mobileModel: null,
          scene: { desktop: null, mobile: null },
          shell: null,
          props: null,
          collision: null,
          navMesh: null,
          anchors: null,
          environment: null,
          environmentAtlas: null,
          lightmap: null,
          lightmaps: null,
          visualReviewPassed: false,
          budgets: null,
        },
        hybrid: {
          desktopBackground: "/city.avif",
          desktopFallback: "/city.webp",
          mobileBackground: "/city-mobile.avif",
          depthMap: null,
        },
        layers: null,
        routes: null,
        spriteAtlas: null,
        hotspots: [],
      },
      restaurant: {
        preferredMode: "full3d",
        full3d: {
          available: true,
          status: "approved",
          model: null,
          mobileModel: null,
          scene: { desktop: "/restaurant-scene.glb", mobile: null },
          shell: "/restaurant-shell.glb",
          props: "/restaurant-props.glb",
          collision: "/restaurant-collision.glb",
          navMesh: "/restaurant-navmesh.glb",
          anchors: [
            {
              id: "consultant-spawn",
              kind: "spawn",
              position: { x: 0, y: 0, z: 0 },
              lookAt: { x: 0, y: 1, z: 1 },
            },
            {
              id: "marina-rocha",
              kind: "npc",
              position: { x: 1.15, y: 0, z: 0.1 },
              lookAt: { x: 0.2, y: 1.2, z: 0 },
            },
            {
              id: "shift-board",
              kind: "hotspot",
              position: { x: 0, y: 0, z: 1.4 },
              lookAt: null,
            },
            {
              id: "absence-notice",
              kind: "hotspot",
              position: { x: -1.3, y: 0, z: 1.3 },
              lookAt: null,
            },
          ],
          environment: "/restaurant.hdr",
          environmentAtlas: null,
          lightmap: null,
          lightmaps: null,
          visualReviewPassed: true,
          budgets: {
            drawCalls: 120,
            triangles: 70000,
            textureMb: 48,
            skinnedMeshes: 2,
            animationClips: 7,
          },
        },
        hybrid: {
          desktopBackground: "/restaurant.avif",
          desktopFallback: "/restaurant.webp",
          mobileBackground: "/restaurant-mobile.avif",
          depthMap: null,
        },
        hotspots: [
          { id: "marina-rocha", label: "Conversar com Marina", x: 50, y: 45, available: true },
          { id: "shift-board", label: "Quadro de escala", x: 24, y: 40, available: true },
          { id: "absence-notice", label: "Aviso de faltas", x: 70, y: 36, available: true },
        ],
      },
    },
    characters: {
      consultant: {
        available: true,
        status: "approved",
        lod0: "/consultant.glb",
        lod1: "/consultant.glb",
        lod2: "/consultant.glb",
        preview: null,
        rig: "/consultant.glb",
        animations: {
          available: true,
          embedded: true,
          source: "/consultant.glb",
          clips: ["idle", "walk", "listen", "talkNeutral", "talkExplain", "reactPositive", "reactConcerned"],
        },
      },
      marina: {
        available: true,
        status: "approved",
        lod0: "/marina.glb",
        lod1: "/marina.glb",
        lod2: "/marina.glb",
        preview: null,
        rig: "/marina.glb",
        animations: {
          available: true,
          embedded: true,
          source: "/marina.glb",
          clips: ["idle", "walk", "listen", "talkNeutral", "talkExplain", "reactPositive", "reactConcerned"],
        },
      },
    },
    animations: {
      available: true,
      status: "approved",
      embedded: true,
      idle: "idle",
      walk: "walk",
      listen: "listen",
      talkNeutral: "talkNeutral",
      talkExplain: "talkExplain",
      reactPositive: "reactPositive",
      reactConcerned: "reactConcerned",
    },
  };
}

describe("createRestaurantRuntimeDefinition", () => {
  it("prefers approved anchors and keeps the runtime out of debug mode", () => {
    const definition = createRestaurantRuntimeDefinition(createManifest());

    expect(definition.debugPrototype).toBe(false);
    expect(definition.spawnPosition).toEqual([0, 0, 0]);
    expect(definition.targets.map((target) => target.id)).toEqual([
      "marina-rocha",
      "shift-board",
      "absence-notice",
    ]);
  });

  it("falls back to debug prototype coordinates only when anchors are absent", () => {
    const manifest = createManifest();
    manifest.scenes.restaurant.full3d.anchors = null;

    const definition = createRestaurantRuntimeDefinition(manifest, { allowDebugPrototype: true });

    expect(definition.debugPrototype).toBe(true);
    expect(definition.spawnPosition).toEqual([0, 0, 4]);
    expect(definition.targets.find((target) => target.id === "shift-board")?.position).toEqual([-2.6, 0.35, -0.8]);
  });
});

describe("RestaurantRuntimeController", () => {
  it("queues Marina and clues, emits typed events, and records firstInteractiveFrame once", async () => {
    let now = 0;
    const events = createRuntimeEventBus<GamingRuntimeEventMap>();
    const queued: string[] = [];
    const started: string[] = [];
    const completed: string[] = [];
    const cameraPresets: string[] = [];
    const firstInteractive: number[] = [];

    events.on("interaction:queued", (payload) => queued.push(payload.targetId ?? ""));
    events.on("interaction:started", (payload) => started.push(payload.targetId ?? ""));
    events.on("interaction:completed", (payload) => completed.push(payload.targetId ?? ""));
    events.on("camera:preset-changed", (payload) => cameraPresets.push(payload.presetId));
    events.on("scene:first-interactive-frame", (payload) => firstInteractive.push(payload.firstInteractiveFrameMs));

    const controller = new RestaurantRuntimeController({
      manifest: createManifest(),
      reducedMotion: false,
      events,
      now: () => now,
    });

    await controller.queueTarget("shift-board");
    await controller.queueTarget("marina-rocha");

    now += 16;
    controller.update(0.016);
    for (let step = 0; step < 12; step += 1) {
      now += 100;
      controller.update(0.1);
      await Promise.resolve();
    }

    const state = controller.getState();
    expect(firstInteractive).toHaveLength(1);
    expect(queued).toEqual(["shift-board", "marina-rocha"]);
    expect(started[0]).toBe("shift-board");
    expect(cameraPresets).toContain("conversation");
    expect(completed).toContain("shift-board");
    expect(completed).toContain("marina-rocha");
    expect(state.completedTargetIds).toContain("shift-board");
    expect(state.activeTargetId).toBeUndefined();
  });

  it("supports click or tap ground movement while keeping follow camera as the default locomotion preset", async () => {
    let now = 0;
    const controller = new RestaurantRuntimeController({
      manifest: createManifest(),
      reducedMotion: false,
      now: () => now,
    });

    const accepted = await controller.requestGroundMove([-1.6, 0, 1.8]);
    expect(accepted).toBe(true);

    now += 16;
    controller.update(0.016);
    now += 400;
    controller.update(0.4);

    const state = controller.getState();
    expect(state.position[0]).toBeLessThan(0);
    expect(state.cameraPresetId).toBe("follow");
    expect(state.firstInteractiveFrameMs).toBeGreaterThanOrEqual(0);
  });
});
