import { describe, expect, it } from "vitest";
import type { GameAssetManifest } from "@/features/mobimedical/gaming/asset-manifest-schema";
import { selectSceneMode } from "@/features/mobimedical/gaming/quality-manager";

function createManifest(): GameAssetManifest {
  return {
    version: 3,
    visualTarget: "cinematic-web-realism",
    cdnBaseUrl: "",
    references: { cityDesktop: "/city.png", restaurantDesktop: "/restaurant.png" },
    scenes: {
      city: {
        preferredMode: "hybrid" as const,
        full3d: {
          available: false,
          status: "placeholder" as const,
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
        preferredMode: "full3d" as const,
        full3d: {
          available: true,
          status: "placeholder" as const,
          model: null,
          mobileModel: null,
          scene: { desktop: null, mobile: null },
          shell: "/shell.glb",
          props: "/props.glb",
          collision: "/collision.glb",
          navMesh: null,
          anchors: null,
          environment: "/room.hdr",
          environmentAtlas: null,
          lightmap: null,
          lightmaps: null,
          budgets: { drawCalls: 180, triangles: 95000, textureMb: 64, skinnedMeshes: 2, animationClips: 7 },
          visualReviewPassed: false,
        },
        hybrid: {
          desktopBackground: "/restaurant.avif",
          desktopFallback: "/restaurant.webp",
          mobileBackground: "/restaurant-mobile.avif",
          depthMap: null,
        },
        hotspots: [],
      },
    },
    characters: {
      consultant: {
        available: true,
        status: "placeholder" as const,
        lod0: "/consultant.glb",
        lod1: "/consultant.glb",
        lod2: "/consultant.glb",
        preview: null,
        rig: "/consultant.glb",
        animations: {
          available: true,
          embedded: true,
          source: "/consultant.glb",
          clips: ["idle", "walk", "talkNeutral"],
        },
      },
      marina: {
        available: true,
        status: "placeholder" as const,
        lod0: "/marina.glb",
        lod1: "/marina.glb",
        lod2: "/marina.glb",
        preview: null,
        rig: "/marina.glb",
        animations: {
          available: true,
          embedded: true,
          source: "/marina.glb",
          clips: ["idle", "walk", "talkNeutral"],
        },
      },
    },
    animations: {
      available: true,
      status: "placeholder" as const,
      embedded: true,
      idle: "idle",
      walk: "walk",
      listen: "idle",
      talkNeutral: "interact-right",
      talkExplain: "interact-left",
      reactPositive: "emote-yes",
      reactConcerned: "emote-no",
    },
  };
}

describe("selectSceneMode", () => {
  it("falls back to hybrid while the restaurant package is still placeholder", () => {
    const selection = selectSceneMode(createManifest(), "restaurant");
    expect(selection).toEqual({ mode: "hybrid", reason: "gate de qualidade 3D nao aprovado" });
  });

  it("releases restaurant full3d only after approval, navmesh, anchors and review", () => {
    const manifest = createManifest();
    manifest.scenes.restaurant.full3d.status = "approved";
    manifest.scenes.restaurant.full3d.scene = { desktop: "/restaurant-desktop-scene.glb", mobile: "/restaurant-mobile-scene.glb" };
    manifest.scenes.restaurant.full3d.navMesh = "/restaurant-navmesh.glb";
    manifest.scenes.restaurant.full3d.anchors = [
      { id: "spawn-consultant", kind: "spawn", position: { x: 0, y: 0, z: 0 } },
      { id: "marina-rocha", kind: "npc", position: { x: 2, y: 0, z: 1 } },
    ];
    manifest.scenes.restaurant.full3d.visualReviewPassed = true;
    manifest.characters.consultant.status = "approved";
    manifest.characters.marina.status = "approved";
    manifest.animations.status = "approved";

    expect(selectSceneMode(manifest, "restaurant")).toEqual({ mode: "full3d", reason: "pacote 3D aprovado" });
  });

  it("requires city visual review and an approved model package before enabling full3d", () => {
    const manifest = createManifest();
    manifest.scenes.city.preferredMode = "full3d";
    manifest.scenes.city.full3d.available = true;
    manifest.scenes.city.full3d.status = "approved";
    manifest.scenes.city.full3d.model = "/city.glb";
    manifest.scenes.city.full3d.environment = "/city.hdr";
    manifest.scenes.city.full3d.visualReviewPassed = true;

    expect(selectSceneMode(manifest, "city")).toEqual({ mode: "full3d", reason: "pacote 3D aprovado" });
  });

  it("keeps the accessibility override above asset quality gates", () => {
    expect(selectSceneMode(createManifest(), "restaurant", true)).toEqual({
      mode: "essential",
      reason: "preferencia de acessibilidade",
    });
  });
});
