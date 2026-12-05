import type { GameAssetManifest, GameRenderMode } from "@/features/mobimedical/gaming/asset-manifest-schema";
import type { GameProfileSummary } from "@/features/mobimedical/gaming/types";

export type RuntimeQualityProfile = "economy" | "balanced" | "high";

type NavigatorWithMemory = Navigator & { deviceMemory?: number };

function hasApprovedCharacterAssets(character: GameAssetManifest["characters"]["consultant"]) {
  return character.available
    && character.status === "approved"
    && Boolean(character.rig)
    && character.animations.available
    && character.animations.clips.length > 0;
}

function hasApprovedSharedAnimations(manifest: GameAssetManifest) {
  return manifest.animations.available
    && manifest.animations.status === "approved"
    && Boolean(manifest.animations.idle)
    && Boolean(manifest.animations.walk)
    && Boolean(manifest.animations.listen)
    && Boolean(manifest.animations.talkNeutral)
    && Boolean(manifest.animations.talkExplain)
    && Boolean(manifest.animations.reactPositive)
    && Boolean(manifest.animations.reactConcerned);
}

function hasRequiredRestaurantAnchors(manifest: GameAssetManifest) {
  const anchors = manifest.scenes.restaurant.full3d.anchors;
  if (!Array.isArray(anchors)) return false;
  const hasSpawn = anchors.some((anchor) => anchor.kind === "spawn");
  const hasMarina = anchors.some((anchor) => anchor.id === "marina-rocha" || anchor.kind === "npc");
  const hasEveryHotspot = manifest.scenes.restaurant.hotspots
    .filter((hotspot) => hotspot.available && hotspot.id !== "marina-rocha")
    .every((hotspot) => anchors.some((anchor) => anchor.id === hotspot.id || anchor.id === `hotspot:${hotspot.id}`));
  return hasSpawn && hasMarina && hasEveryHotspot;
}

function isCityFull3dReady(manifest: GameAssetManifest) {
  const full3d = manifest.scenes.city.full3d;
  return full3d.available
    && full3d.status === "approved"
    && full3d.visualReviewPassed
    && Boolean(full3d.environment)
    && Boolean(full3d.model || full3d.mobileModel);
}

function isRestaurantFull3dReady(manifest: GameAssetManifest) {
  const full3d = manifest.scenes.restaurant.full3d;
  return full3d.available
    && full3d.status === "approved"
    && full3d.visualReviewPassed
    && Boolean(full3d.scene.desktop)
    && Boolean(full3d.scene.mobile)
    && Boolean(full3d.collision)
    && Boolean(full3d.navMesh)
    && hasRequiredRestaurantAnchors(manifest)
    && hasApprovedCharacterAssets(manifest.characters.consultant)
    && hasApprovedCharacterAssets(manifest.characters.marina)
    && hasApprovedSharedAnimations(manifest);
}

function isSceneFull3dReady(manifest: GameAssetManifest, scene: "city" | "restaurant") {
  return scene === "city" ? isCityFull3dReady(manifest) : isRestaurantFull3dReady(manifest);
}

export function resolveQualityProfile(preference: GameProfileSummary["qualityPreference"] = "auto"): RuntimeQualityProfile {
  if (preference !== "auto") return preference;
  if (typeof window === "undefined") return "balanced";
  const memory = (navigator as NavigatorWithMemory).deviceMemory;
  if (window.innerWidth < 480 || (typeof memory === "number" && memory <= 4)) return "economy";
  if (window.innerWidth >= 1280 && (memory === undefined || memory >= 8)) return "high";
  return "balanced";
}

export function selectSceneMode(
  manifest: GameAssetManifest,
  scene: "city" | "restaurant",
  essentialMode = false
): { mode: GameRenderMode; reason: string } {
  if (essentialMode) return { mode: "essential", reason: "preferencia de acessibilidade" };
  const sceneDefinition = manifest.scenes[scene];
  const full3dReady = isSceneFull3dReady(manifest, scene);
  if (sceneDefinition.preferredMode === "full3d" && full3dReady) return { mode: "full3d", reason: "pacote 3D aprovado" };
  if (sceneDefinition.preferredMode === "full3d") return { mode: "hybrid", reason: "gate de qualidade 3D nao aprovado" };
  return { mode: "hybrid", reason: full3dReady ? "preferencia editorial" : "assets 3D ainda em placeholder/candidate" };
}
