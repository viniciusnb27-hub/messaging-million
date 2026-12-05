import type { GameAssetManifest, GameRenderMode } from "@/features/mobimedical/gaming/asset-manifest-schema";
import type { RuntimeQualityProfile } from "@/features/mobimedical/gaming/quality-manager";

export type RuntimeSceneId = "city" | "restaurant";
export type RuntimeSurface = "desktop" | "mobile";

export type RuntimeAssetKind =
  | "background"
  | "collision"
  | "character"
  | "environment"
  | "lightmap"
  | "model"
  | "navmesh"
  | "prop";

export type RuntimeAnimationMap = Readonly<Partial<Record<
  "idle" | "walk" | "listen" | "talkNeutral" | "talkExplain" | "reactPositive" | "reactConcerned",
  string
>>>;

export type RuntimeAssetDescriptor = {
  id: string;
  kind: RuntimeAssetKind;
  uri: string;
  sceneId: RuntimeSceneId;
  mode: GameRenderMode;
  critical: boolean;
  metadata?: Readonly<Record<string, unknown>>;
};

function resolveAbsoluteUrl(baseUrl: string, assetPath: string) {
  return baseUrl ? new URL(assetPath, baseUrl).toString() : assetPath;
}

function compactPaths(...paths: Array<string | null>) {
  return paths.filter((value): value is string => Boolean(value));
}

function createDescriptor(
  sceneId: RuntimeSceneId,
  mode: GameRenderMode,
  id: string,
  kind: RuntimeAssetKind,
  uri: string,
  critical = true,
  metadata?: Readonly<Record<string, unknown>>
): RuntimeAssetDescriptor {
  return { id, kind, uri, sceneId, mode, critical, metadata };
}

export class RuntimeAssetRegistry {
  private readonly descriptors = new Map<string, RuntimeAssetDescriptor>();
  private readonly baseUrl: string;

  constructor(baseUrl = "") {
    this.baseUrl = baseUrl;
  }

  register(descriptor: RuntimeAssetDescriptor) {
    if (this.descriptors.has(descriptor.id)) {
      throw new Error(`Duplicate runtime asset id: ${descriptor.id}`);
    }
    const resolvedDescriptor = {
      ...descriptor,
      uri: resolveAbsoluteUrl(this.baseUrl, descriptor.uri),
    };
    this.descriptors.set(descriptor.id, resolvedDescriptor);
    return resolvedDescriptor;
  }

  registerMany(descriptors: readonly RuntimeAssetDescriptor[]) {
    descriptors.forEach((descriptor) => this.register(descriptor));
    return this;
  }

  has(id: string) {
    return this.descriptors.has(id);
  }

  get(id: string) {
    return this.descriptors.get(id);
  }

  list(kind?: RuntimeAssetKind) {
    const items = Array.from(this.descriptors.values());
    return kind ? items.filter((descriptor) => descriptor.kind === kind) : items;
  }

  resolveUri(asset: string | RuntimeAssetDescriptor) {
    const descriptor = typeof asset === "string" ? this.get(asset) : asset;
    if (!descriptor) {
      throw new Error(`Unknown runtime asset: ${typeof asset === "string" ? asset : asset.id}`);
    }
    return descriptor.uri;
  }
}

export function resolveRuntimeAnimationMap(manifest: GameAssetManifest): RuntimeAnimationMap {
  return {
    idle: manifest.animations.idle ?? undefined,
    walk: manifest.animations.walk ?? undefined,
    listen: manifest.animations.listen ?? undefined,
    talkNeutral: manifest.animations.talkNeutral ?? undefined,
    talkExplain: manifest.animations.talkExplain ?? undefined,
    reactPositive: manifest.animations.reactPositive ?? undefined,
    reactConcerned: manifest.animations.reactConcerned ?? undefined,
  };
}

export function createSceneAssetRegistry(
  manifest: GameAssetManifest,
  sceneId: RuntimeSceneId,
  mode: GameRenderMode,
  options: {
    surface?: RuntimeSurface;
    quality?: RuntimeQualityProfile;
  } = {}
) {
  const registry = new RuntimeAssetRegistry(manifest.cdnBaseUrl);
  const scene = manifest.scenes[sceneId];

  if (mode === "hybrid") {
    registry.registerMany([
      createDescriptor(sceneId, mode, `${sceneId}:background:desktop`, "background", scene.hybrid.desktopBackground),
      createDescriptor(sceneId, mode, `${sceneId}:background:mobile`, "background", scene.hybrid.mobileBackground),
      createDescriptor(sceneId, mode, `${sceneId}:background:fallback`, "background", scene.hybrid.desktopFallback, false),
      ...compactPaths(scene.hybrid.depthMap).map((path) =>
        createDescriptor(sceneId, mode, `${sceneId}:background:depth`, "background", path, false)
      ),
    ]);
    return registry;
  }

  if (mode === "essential") {
    return registry;
  }

  if (sceneId === "city") {
    const surface = options.surface ?? "desktop";
    const modelPath = surface === "mobile"
      ? scene.full3d.mobileModel ?? scene.full3d.model
      : scene.full3d.model ?? scene.full3d.mobileModel;
    if (modelPath) registry.register(createDescriptor(sceneId, mode, `city:model:${surface}`, "model", modelPath));
    if (scene.full3d.environment) {
      registry.register(createDescriptor(sceneId, mode, "city:environment", "environment", scene.full3d.environment, false));
    }
    return registry;
  }

  const surface = options.surface ?? "desktop";
  const quality = options.quality ?? "balanced";
  const scenePath = scene.full3d.scene[surface];
  const selectCharacterLod = (character: GameAssetManifest["characters"]["consultant"]) => {
    if (surface === "mobile" || quality === "economy") return character.lod2 ?? character.lod1 ?? character.lod0;
    if (quality === "balanced") return character.lod1 ?? character.lod0;
    return character.lod0;
  };
  const descriptors: RuntimeAssetDescriptor[] = [];
  const add = (id: string, kind: RuntimeAssetKind, uri: string | null, critical = true) => {
    if (uri) descriptors.push(createDescriptor(sceneId, mode, id, kind, uri, critical));
  };

  add(`restaurant:scene:${surface}`, "model", scenePath);
  add("restaurant:props", "prop", scene.full3d.props, false);
  add("restaurant:collision", "collision", scene.full3d.collision);
  add("restaurant:environment", "environment", scene.full3d.environment, false);
  add("restaurant:lightmap", "lightmap", scene.full3d.lightmap, false);
  add("restaurant:navmesh", "navmesh", scene.full3d.navMesh);
  add("restaurant:character:consultant", "character", selectCharacterLod(manifest.characters.consultant));
  add("restaurant:character:marina", "character", selectCharacterLod(manifest.characters.marina));
  registry.registerMany(descriptors);

  return registry;
}
