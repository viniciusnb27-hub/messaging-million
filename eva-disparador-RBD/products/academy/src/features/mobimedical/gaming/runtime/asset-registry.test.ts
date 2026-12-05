import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";
import { gameAssetManifestSchema } from "@/features/mobimedical/gaming/asset-manifest-schema";
import { createSceneAssetRegistry, RuntimeAssetRegistry } from "./asset-registry";

function loadManifest() {
  return gameAssetManifestSchema.parse(JSON.parse(readFileSync("public/game/manifests/asset-manifest.json", "utf8")));
}

describe("RuntimeAssetRegistry", () => {
  it("resolves CDN URLs before descriptors reach the engine adapter", () => {
    const registry = new RuntimeAssetRegistry("https://cdn.example.com/game/");
    registry.register({
      id: "scene",
      kind: "model",
      uri: "restaurant/scene.glb",
      sceneId: "restaurant",
      mode: "full3d",
      critical: true,
    });

    expect(registry.get("scene")?.uri).toBe("https://cdn.example.com/game/restaurant/scene.glb");
    expect(registry.resolveUri("scene")).toBe("https://cdn.example.com/game/restaurant/scene.glb");
  });

  it("loads only the requested surface and a quality-appropriate character LOD", () => {
    const manifest = loadManifest();
    manifest.scenes.restaurant.full3d.scene.desktop = "/desktop.glb";
    manifest.scenes.restaurant.full3d.scene.mobile = "/mobile.glb";
    manifest.characters.consultant.lod0 = "/consultant-lod0.glb";
    manifest.characters.consultant.lod1 = "/consultant-lod1.glb";
    manifest.characters.consultant.lod2 = "/consultant-lod2.glb";
    manifest.characters.marina.lod0 = "/marina-lod0.glb";
    manifest.characters.marina.lod1 = "/marina-lod1.glb";
    manifest.characters.marina.lod2 = "/marina-lod2.glb";

    const mobile = createSceneAssetRegistry(manifest, "restaurant", "full3d", {
      quality: "high",
      surface: "mobile",
    });
    expect(mobile.has("restaurant:scene:mobile")).toBe(true);
    expect(mobile.has("restaurant:scene:desktop")).toBe(false);
    expect(mobile.get("restaurant:character:consultant")?.uri).toBe("/consultant-lod2.glb");

    const desktop = createSceneAssetRegistry(manifest, "restaurant", "full3d", {
      quality: "high",
      surface: "desktop",
    });
    expect(desktop.has("restaurant:scene:desktop")).toBe(true);
    expect(desktop.has("restaurant:scene:mobile")).toBe(false);
    expect(desktop.get("restaurant:character:marina")?.uri).toBe("/marina-lod0.glb");
  });
});
