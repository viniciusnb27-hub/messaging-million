import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";
import { gameAssetManifestSchema, type GameAssetManifest } from "@/features/mobimedical/gaming/asset-manifest-schema";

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
        preferredMode: "hybrid" as const,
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

describe("game asset manifest", () => {
  it("accepts the explicit hybrid fallback with optional city overlays unset", () => {
    expect(gameAssetManifestSchema.parse(createManifest()).scenes.restaurant.preferredMode).toBe("hybrid");
  });

  it("rejects restaurant full3d while the package is still placeholder and lacks nav data", () => {
    const manifest = createManifest();
    manifest.scenes.restaurant.preferredMode = "full3d";
    expect(gameAssetManifestSchema.safeParse(manifest).success).toBe(false);
  });

  it("rejects an approved restaurant package without both final scene variants", () => {
    const manifest = createManifest();
    manifest.scenes.restaurant.preferredMode = "full3d";
    manifest.scenes.restaurant.full3d.status = "approved";
    manifest.scenes.restaurant.full3d.scene = { desktop: "/restaurant-desktop.glb", mobile: null };
    manifest.scenes.restaurant.full3d.navMesh = "/restaurant-navmesh.bin";
    manifest.scenes.restaurant.full3d.anchors = [
      { id: "spawn", kind: "spawn", position: { x: 0, y: 0, z: 0 } },
    ];
    manifest.scenes.restaurant.full3d.visualReviewPassed = true;
    manifest.characters.consultant.status = "approved";
    manifest.characters.marina.status = "approved";
    manifest.animations.status = "approved";

    expect(gameAssetManifestSchema.safeParse(manifest).success).toBe(false);
  });

  it("accepts a fully approved restaurant package with navmesh, anchors and reviewed assets", () => {
    const manifest = createManifest();
    manifest.scenes.restaurant.preferredMode = "full3d";
    manifest.scenes.restaurant.full3d.status = "approved";
    manifest.scenes.restaurant.full3d.scene = { desktop: "/restaurant-desktop-scene.glb", mobile: "/restaurant-mobile-scene.glb" };
    manifest.scenes.restaurant.full3d.navMesh = "/restaurant-navmesh.glb";
    manifest.scenes.restaurant.full3d.anchors = [
      { id: "spawn-consultant", kind: "spawn", position: { x: 0, y: 0, z: 0 }, lookAt: { x: 1, y: 0, z: 0 } },
      { id: "marina-rocha", kind: "npc", position: { x: 3.2, y: 0, z: -1.5 } },
    ];
    manifest.scenes.restaurant.full3d.environmentAtlas = {
      image: "/restaurant-env-atlas.webp",
      data: "/restaurant-env-atlas.json",
      status: "approved",
    };
    manifest.scenes.restaurant.full3d.lightmaps = [
      { id: "kitchen-main", path: "/restaurant-lightmap-01.webp", status: "approved" },
    ];
    manifest.scenes.restaurant.full3d.visualReviewPassed = true;
    manifest.characters.consultant.status = "approved";
    manifest.characters.marina.status = "approved";
    manifest.animations.status = "approved";

    expect(gameAssetManifestSchema.parse(manifest).scenes.restaurant.preferredMode).toBe("full3d");
  });

  it("accepts the checked-in v3 manifest with placeholder assets routed to hybrid", () => {
    const manifest = JSON.parse(readFileSync("public/game/manifests/asset-manifest.json", "utf8"));
    expect(gameAssetManifestSchema.parse(manifest).scenes.restaurant.preferredMode).toBe("hybrid");
  });
});
