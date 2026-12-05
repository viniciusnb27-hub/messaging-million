import { z } from "zod";

const assetPathSchema = z.string().startsWith("/").nullable();
const assetStatusSchema = z.enum(["placeholder", "candidate", "approved"]);

const hybridSceneSchema = z.object({
  desktopBackground: assetPathSchema.unwrap(),
  desktopFallback: assetPathSchema.unwrap(),
  mobileBackground: assetPathSchema.unwrap(),
  depthMap: assetPathSchema,
}).strict();

const hotspotSchema = z.object({
  id: z.string().min(1),
  label: z.string().min(1),
  x: z.number().min(0).max(100),
  y: z.number().min(0).max(100),
  available: z.boolean(),
}).strict();

const budgetSchema = z.object({
  drawCalls: z.number().int().positive().nullable(),
  triangles: z.number().int().positive().nullable(),
  textureMb: z.number().positive().nullable(),
  skinnedMeshes: z.number().int().nonnegative().nullable(),
  animationClips: z.number().int().nonnegative().nullable(),
}).strict();

const atlasSchema = z.object({
  image: assetPathSchema.unwrap(),
  data: assetPathSchema.unwrap(),
  status: assetStatusSchema,
}).strict();

const cityLayerSchema = z.object({
  id: z.string().min(1),
  image: assetPathSchema.unwrap(),
  depth: z.number(),
  status: assetStatusSchema,
}).strict();

const cityRoutePointSchema = z.object({
  x: z.number().min(0).max(100),
  y: z.number().min(0).max(100),
}).strict();

const cityRouteSchema = z.object({
  id: z.string().min(1),
  points: z.array(cityRoutePointSchema).min(2),
  status: assetStatusSchema,
}).strict();

const sceneVariantSchema = z.object({
  desktop: assetPathSchema,
  mobile: assetPathSchema,
}).strict();

const full3dSceneSchema = z.object({
  available: z.boolean(),
  status: assetStatusSchema,
  model: assetPathSchema,
  mobileModel: assetPathSchema,
  scene: sceneVariantSchema,
  shell: assetPathSchema,
  props: assetPathSchema,
  collision: assetPathSchema,
  navMesh: assetPathSchema,
  anchors: z.array(z.object({
    id: z.string().min(1),
    kind: z.enum(["spawn", "focus", "hotspot", "npc"]),
    position: z.object({
      x: z.number(),
      y: z.number(),
      z: z.number(),
    }).strict(),
    lookAt: z.object({
      x: z.number(),
      y: z.number(),
      z: z.number(),
    }).strict().nullable().optional(),
  }).strict()).min(1).nullable(),
  environment: assetPathSchema,
  environmentAtlas: atlasSchema.nullable(),
  lightmap: assetPathSchema,
  lightmaps: z.array(z.object({
    id: z.string().min(1),
    path: assetPathSchema.unwrap(),
    status: assetStatusSchema,
  }).strict()).nullable(),
  visualReviewPassed: z.boolean().default(false),
  budgets: budgetSchema.nullable(),
}).strict();

const citySceneSchema = z.object({
  preferredMode: z.enum(["full3d", "hybrid", "essential"]),
  full3d: full3dSceneSchema,
  hybrid: hybridSceneSchema,
  layers: z.array(cityLayerSchema).nullable().optional(),
  routes: z.array(cityRouteSchema).nullable().optional(),
  spriteAtlas: atlasSchema.nullable().optional(),
  hotspots: z.array(hotspotSchema),
}).strict();

const restaurantSceneSchema = z.object({
  preferredMode: z.enum(["full3d", "hybrid", "essential"]),
  full3d: full3dSceneSchema,
  hybrid: hybridSceneSchema,
  hotspots: z.array(hotspotSchema),
}).strict();

const characterAnimationSetSchema = z.object({
  available: z.boolean(),
  embedded: z.boolean().default(false),
  source: assetPathSchema,
  clips: z.array(z.string().min(1)),
}).strict();

const characterSchema = z.object({
  available: z.boolean(),
  status: assetStatusSchema,
  lod0: assetPathSchema,
  lod1: assetPathSchema,
  lod2: assetPathSchema,
  preview: assetPathSchema,
  rig: assetPathSchema,
  animations: characterAnimationSetSchema,
}).strict();

const animationManifestSchema = z.object({
  available: z.boolean(),
  status: assetStatusSchema,
  embedded: z.boolean().default(false),
  idle: z.string().min(1).nullable(),
  walk: z.string().min(1).nullable(),
  listen: z.string().min(1).nullable(),
  talkNeutral: z.string().min(1).nullable(),
  talkExplain: z.string().min(1).nullable(),
  reactPositive: z.string().min(1).nullable(),
  reactConcerned: z.string().min(1).nullable(),
}).strict();

function characterApproved(character: z.infer<typeof characterSchema>) {
  return character.available
    && character.status === "approved"
    && Boolean(character.rig)
    && character.animations.available
    && character.animations.clips.length > 0;
}

function animationSetApproved(animations: z.infer<typeof animationManifestSchema>) {
  return animations.available
    && animations.status === "approved"
    && Boolean(animations.idle)
    && Boolean(animations.walk)
    && Boolean(animations.listen)
    && Boolean(animations.talkNeutral)
    && Boolean(animations.talkExplain)
    && Boolean(animations.reactPositive)
    && Boolean(animations.reactConcerned);
}

const gameAssetManifestBaseSchema = z.object({
  version: z.number().int().min(3),
  visualTarget: z.literal("cinematic-web-realism"),
  cdnBaseUrl: z.string(),
  references: z.object({
    cityDesktop: assetPathSchema.unwrap(),
    restaurantDesktop: assetPathSchema.unwrap(),
  }).strict(),
  scenes: z.object({ city: citySceneSchema, restaurant: restaurantSceneSchema }).strict(),
  characters: z.object({ consultant: characterSchema, marina: characterSchema }).strict(),
  animations: animationManifestSchema,
}).strict();

function restaurantAnchorsComplete(manifest: z.infer<typeof gameAssetManifestBaseSchema>) {
  const anchors = manifest.scenes.restaurant.full3d.anchors;
  if (!Array.isArray(anchors)) return false;
  const hasSpawn = anchors.some((anchor) => anchor.kind === "spawn");
  const hasMarina = anchors.some((anchor) => anchor.id === "marina-rocha" || anchor.kind === "npc");
  const hasEveryHotspot = manifest.scenes.restaurant.hotspots
    .filter((hotspot) => hotspot.available && hotspot.id !== "marina-rocha")
    .every((hotspot) => anchors.some((anchor) => anchor.id === hotspot.id || anchor.id === `hotspot:${hotspot.id}`));
  return hasSpawn && hasMarina && hasEveryHotspot;
}

export const gameAssetManifestSchema = gameAssetManifestBaseSchema.superRefine((manifest, context) => {
  const cityReady = manifest.scenes.city.full3d.available
    && manifest.scenes.city.full3d.status === "approved"
    && manifest.scenes.city.full3d.visualReviewPassed
    && Boolean(manifest.scenes.city.full3d.environment)
    && Boolean(manifest.scenes.city.full3d.model || manifest.scenes.city.full3d.mobileModel);
  if (manifest.scenes.city.preferredMode === "full3d" && !cityReady) {
    context.addIssue({
      code: "custom",
      path: ["scenes", "city", "preferredMode"],
      message: "full3d exige pacote approved, environment e visual review aprovados.",
    });
  }

  const restaurantReady = manifest.scenes.restaurant.full3d.available
    && manifest.scenes.restaurant.full3d.status === "approved"
    && manifest.scenes.restaurant.full3d.visualReviewPassed
    && Boolean(manifest.scenes.restaurant.full3d.scene.desktop)
    && Boolean(manifest.scenes.restaurant.full3d.scene.mobile)
    && Boolean(manifest.scenes.restaurant.full3d.collision)
    && Boolean(manifest.scenes.restaurant.full3d.navMesh)
    && restaurantAnchorsComplete(manifest)
    && characterApproved(manifest.characters.consultant)
    && characterApproved(manifest.characters.marina)
    && animationSetApproved(manifest.animations);
  if (manifest.scenes.restaurant.preferredMode === "full3d" && !restaurantReady) {
    context.addIssue({
      code: "custom",
      path: ["scenes", "restaurant", "preferredMode"],
      message: "full3d exige cenas desktop/mobile, collision, navMesh, anchors e assets aprovados.",
    });
  }
});

export type GameAssetManifest = z.infer<typeof gameAssetManifestSchema>;
export type GameAssetApprovalStatus = z.infer<typeof assetStatusSchema>;
export type GameAssetHotspot = z.infer<typeof hotspotSchema>;
export type GameRenderMode = "full3d" | "hybrid" | "essential";
