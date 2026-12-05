import type { GameAssetManifest } from "@/features/mobimedical/gaming/asset-manifest-schema";
import { kitchenMission } from "@/features/mobimedical/gaming/mission-definition";
import type { RuntimeQualityProfile } from "@/features/mobimedical/gaming/quality-manager";
import { restaurantMarinaSpawn, restaurantPlayerSpawn, restaurantWalkBounds } from "@/features/mobimedical/gaming/restaurant-3d-layout";
import { resolveRuntimeAnimationMap, type RuntimeAssetDescriptor } from "./asset-registry";
import { CameraDirector, type CameraPose } from "./camera/director";
import { getCameraPreset, type CameraPresetId } from "./camera/presets";
import { InteractionController } from "./interactions/controller";
import { InteractionRegistry } from "./interactions/registry";
import { NavigationService } from "./navigation/navigation-service";
import { RecastNavigationService } from "./navigation/recast-navigation-service";
import { PathFollower } from "./navigation/path-follower";
import type { NavigationMeshAdapter, NavigationPath, Vector3 } from "./navigation/types";
import type { PlayCanvasEngineAdapter } from "./playcanvas-runtime";
import { RuntimeProfiler } from "./runtime-profiler";
import type { GamingRuntimeEventMap, RuntimeEventBus, SceneVisualCommand } from "./runtime-events";

type PlayCanvasModule = typeof import("playcanvas");
type PlayCanvasApplication = import("playcanvas").Application;
type PlayCanvasContainer = import("playcanvas").ContainerResource & { animations: import("playcanvas").Asset[] };
type PlayCanvasEntity = import("playcanvas").Entity;
type PlayCanvasMeshInstance = import("playcanvas").MeshInstance;
type PlayCanvasRenderComponent = import("playcanvas").RenderComponent;
type PlayCanvasTexture = import("playcanvas").Texture;
type PlayCanvasCollisionSurface = {
  bounds: import("playcanvas").BoundingBox;
  triangles: readonly import("playcanvas").Tri[];
};

type MovementDirection = "forward" | "back" | "left" | "right";

type AnchorDefinition = NonNullable<GameAssetManifest["scenes"]["restaurant"]["full3d"]["anchors"]>[number];

type Bounds2d = {
  minX: number;
  maxX: number;
  minZ: number;
  maxZ: number;
};

export type RestaurantRuntimeTarget = {
  id: string;
  label: string;
  kind: "npc" | "hotspot";
  position: Vector3;
  lookAt?: Vector3;
  interactionId: string;
  maxDistance: number;
  autoOpenConversation: boolean;
};

export type RestaurantRuntimeDefinition = {
  spawnPosition: Vector3;
  walkBounds: Bounds2d;
  targets: readonly RestaurantRuntimeTarget[];
  menuOrder: readonly string[];
  marinaTargetId: string;
  debugPrototype: boolean;
};

export type WorldInteractionMenuAction = {
  id: string;
  label: string;
  kind: "npc" | "hotspot";
  active: boolean;
  pending: boolean;
  completed: boolean;
  disabled: boolean;
};

export type RestaurantRuntimeState = {
  position: Vector3;
  headingRadians: number;
  moving: boolean;
  cameraPresetId: CameraPresetId;
  cameraPose: CameraPose;
  nearMarina: boolean;
  activeTargetId?: string;
  queueSize: number;
  firstInteractiveFrameMs?: number;
  debugPrototype: boolean;
  showConversationAction: boolean;
  completedTargetIds: readonly string[];
};

export type RestaurantSceneSnapshot = {
  cameraPresetId: CameraPresetId;
  nearMarina: boolean;
  activeTargetId?: string;
  queueSize: number;
  firstInteractiveFrameMs?: number;
  debugPrototype: boolean;
  moving: boolean;
  menuActions: readonly WorldInteractionMenuAction[];
  showConversationAction: boolean;
};

export interface RestaurantRuntimeScene {
  destroy(): void;
  subscribe(listener: (snapshot: RestaurantSceneSnapshot) => void): () => void;
  getSnapshot(): RestaurantSceneSnapshot;
  requestGroundMoveFromCanvasPoint(point: {
    clientX: number;
    clientY: number;
    rect: Pick<DOMRect, "left" | "top" | "width" | "height">;
  }): Promise<boolean>;
  queueTarget(targetId: string): Promise<boolean>;
  confirmConversation(): boolean;
  applyVisualCommand(command: SceneVisualCommand): void;
}

type RestaurantRuntimePlan = {
  queueId: string;
  targetId: string;
  interactionId: string;
  label: string;
  destination: Vector3;
  autoOpenConversation: boolean;
};

function distanceBetween(a: Vector3, b: Vector3) {
  return Math.hypot(a[0] - b[0], a[1] - b[1], a[2] - b[2]);
}

function clamp(value: number, min: number, max: number) {
  return Math.min(max, Math.max(min, value));
}

function toVector3(position: { x: number; y: number; z: number }): Vector3 {
  return [position.x, position.y, position.z];
}

function hasLookAt(anchor: AnchorDefinition) {
  return Boolean(anchor.lookAt);
}

function buildWalkBounds(points: readonly Vector3[]) {
  const margin = 2.2;
  const xs = points.map((point) => point[0]);
  const zs = points.map((point) => point[2]);
  return {
    minX: Math.min(...xs) - margin,
    maxX: Math.max(...xs) + margin,
    minZ: Math.min(...zs) - margin,
    maxZ: Math.max(...zs) + margin,
  } satisfies Bounds2d;
}

function getClueFallbackPosition(clueId: string): Vector3 | undefined {
  return kitchenMission.clues.find((clue) => clue.id === clueId)?.position;
}

function pickSpawnAnchor(anchors: readonly AnchorDefinition[]) {
  return anchors.find((anchor) => anchor.kind === "spawn" && /player|consultant/i.test(anchor.id))
    ?? anchors.find((anchor) => anchor.kind === "spawn")
    ?? null;
}

function pickNpcAnchor(anchors: readonly AnchorDefinition[], targetId: string) {
  return anchors.find((anchor) => anchor.id === targetId)
    ?? anchors.find((anchor) => anchor.kind === "npc")
    ?? null;
}

function createTarget(
  id: string,
  label: string,
  position: Vector3,
  kind: "npc" | "hotspot",
  lookAt?: Vector3
): RestaurantRuntimeTarget {
  const marina = id === "marina-rocha";
  return {
    id,
    label,
    kind,
    position,
    lookAt,
    interactionId: marina ? "talk-to-marina" : `inspect:${id}`,
    maxDistance: marina ? 1.7 : 1.15,
    autoOpenConversation: marina,
  };
}

export function createRestaurantRuntimeDefinition(
  manifest: GameAssetManifest,
  options: { allowDebugPrototype?: boolean } = {}
): RestaurantRuntimeDefinition {
  const allowDebugPrototype = options.allowDebugPrototype ?? process.env.NODE_ENV !== "production";
  const restaurant = manifest.scenes.restaurant;
  const availableHotspots = restaurant.hotspots.filter((hotspot) => hotspot.available);
  const hotspotLabels = new Map(availableHotspots.map((hotspot) => [hotspot.id, hotspot.label] as const));
  const menuOrder = availableHotspots.map((hotspot) => hotspot.id);
  const anchors = restaurant.full3d.anchors;

  if (Array.isArray(anchors) && anchors.length > 0) {
    const spawnAnchor = pickSpawnAnchor(anchors);
    const marinaAnchor = pickNpcAnchor(anchors, "marina-rocha");
    const targets: RestaurantRuntimeTarget[] = [];

    if (marinaAnchor) {
      targets.push(createTarget(
        "marina-rocha",
        hotspotLabels.get("marina-rocha") ?? "Conversar com Marina",
        toVector3(marinaAnchor.position),
        "npc",
        hasLookAt(marinaAnchor) ? toVector3(marinaAnchor.lookAt!) : undefined
      ));
    }

    for (const hotspotId of menuOrder) {
      if (hotspotId === "marina-rocha") continue;
      const anchor = anchors.find((candidate) => candidate.id === hotspotId || candidate.id === `hotspot:${hotspotId}`);
      if (!anchor) continue;
      targets.push(createTarget(
        hotspotId,
        hotspotLabels.get(hotspotId) ?? hotspotId,
        toVector3(anchor.position),
        "hotspot",
        hasLookAt(anchor) ? toVector3(anchor.lookAt!) : undefined
      ));
    }

    const spawnPosition = spawnAnchor ? toVector3(spawnAnchor.position) : ([0, 0, 3] as Vector3);
    return {
      spawnPosition,
      walkBounds: buildWalkBounds([spawnPosition, ...targets.map((target) => target.position)]),
      targets,
      menuOrder: menuOrder.filter((id) => targets.some((target) => target.id === id)),
      marinaTargetId: "marina-rocha",
      debugPrototype: false,
    };
  }

  if (!allowDebugPrototype) {
    throw new Error("Restaurant 3D runtime requires approved anchors outside debug builds.");
  }

  const debugTargets: RestaurantRuntimeTarget[] = [];
  debugTargets.push(createTarget("marina-rocha", hotspotLabels.get("marina-rocha") ?? "Conversar com Marina", restaurantMarinaSpawn, "npc"));
  for (const hotspotId of menuOrder) {
    if (hotspotId === "marina-rocha") continue;
    const position = getClueFallbackPosition(hotspotId);
    if (!position) continue;
    debugTargets.push(createTarget(hotspotId, hotspotLabels.get(hotspotId) ?? hotspotId, position, "hotspot"));
  }

  return {
    spawnPosition: restaurantPlayerSpawn,
    walkBounds: { ...restaurantWalkBounds },
    targets: debugTargets,
    menuOrder: menuOrder.filter((id) => debugTargets.some((target) => target.id === id)),
    marinaTargetId: "marina-rocha",
    debugPrototype: true,
  };
}

function createCameraPose(
  director: CameraDirector,
  position: Vector3,
  headingRadians: number,
  presetId: CameraPresetId,
  focusTarget?: Vector3
) {
  return director.compose(position, headingRadians, presetId, focusTarget);
}

export class RestaurantRuntimeController {
  private readonly definition: RestaurantRuntimeDefinition;
  private readonly events?: RuntimeEventBus<GamingRuntimeEventMap>;
  private readonly profiler: RuntimeProfiler;
  private readonly onMarinaReady?: () => void;
  private readonly onClueDiscovered?: (clueId: string) => void;
  private readonly now: () => number;
  private readonly navigation: NavigationService;
  private readonly navMesh?: NavigationMeshAdapter;
  private readonly pathFollower: PathFollower;
  private readonly interactionController: InteractionController;
  private readonly cameraDirector = new CameraDirector();
  private readonly menuOrder: readonly string[];
  private readonly targetById = new Map<string, RestaurantRuntimeTarget>();
  private readonly completedTargetIds = new Set<string>();
  private readonly plans = new Map<string, RestaurantRuntimePlan>();
  private readonly pressedDirections = new Set<MovementDirection>();
  private readonly startedAt: number;
  private currentAction?: RestaurantRuntimePlan;
  private activeMovementMode: "none" | "ground" | "queued" = "none";
  private lastPresetId?: CameraPresetId;
  private lastMovementState?: boolean;
  private lastPosition: Vector3;
  private lastHint = "";
  private lastHintEmphasis: "info" | "warning" | "success" = "info";
  private planning = false;
  private conversationOpened = false;
  private state: RestaurantRuntimeState;

  constructor(options: {
    manifest: GameAssetManifest;
    reducedMotion: boolean;
    allowDebugPrototype?: boolean;
    events?: RuntimeEventBus<GamingRuntimeEventMap>;
    profiler?: RuntimeProfiler;
    now?: () => number;
    onMarinaReady?: () => void;
    onClueDiscovered?: (clueId: string) => void;
    navMesh?: NavigationMeshAdapter;
  }) {
    this.definition = createRestaurantRuntimeDefinition(options.manifest, {
      allowDebugPrototype: options.allowDebugPrototype,
    });
    this.events = options.events;
    this.profiler = options.profiler ?? new RuntimeProfiler();
    this.onMarinaReady = options.onMarinaReady;
    this.onClueDiscovered = options.onClueDiscovered;
    this.navMesh = options.navMesh;
    this.navigation = new NavigationService({ navMesh: options.navMesh });
    this.now = options.now ?? (() => (typeof performance !== "undefined" ? performance.now() : Date.now()));
    this.startedAt = this.now();
    this.pathFollower = new PathFollower(this.definition.spawnPosition, {
      speedUnitsPerSecond: options.reducedMotion ? 2.4 : 3.4,
      arrivalThreshold: 0.08,
    });
    this.menuOrder = this.definition.menuOrder;
    this.definition.targets.forEach((target) => this.targetById.set(target.id, target));
    const registry = new InteractionRegistry().registerMany(this.definition.targets.map((target) => ({
      id: target.interactionId,
      label: target.label,
      actorId: "consultant",
      targetId: target.id,
      maxDistance: target.maxDistance,
      once: target.kind === "hotspot",
      priority: target.kind === "npc" ? 10 : 5,
    })));
    this.interactionController = new InteractionController({
      registry,
      now: this.now,
    });
    this.lastPosition = this.definition.spawnPosition;
    this.state = {
      position: this.definition.spawnPosition,
      headingRadians: Math.PI,
      moving: false,
      cameraPresetId: "follow",
      cameraPose: createCameraPose(this.cameraDirector, this.definition.spawnPosition, Math.PI, "follow", this.getMarinaPosition()),
      nearMarina: false,
      queueSize: 0,
      debugPrototype: this.definition.debugPrototype,
      showConversationAction: false,
      completedTargetIds: [],
    };
    this.setHint("Clique ou toque no piso para mover. Use Marina e as pistas como próxima ação.");
  }

  getDefinition() {
    return this.definition;
  }

  dispose() {
    if (this.navMesh && "dispose" in this.navMesh && typeof this.navMesh.dispose === "function") {
      this.navMesh.dispose();
    }
  }

  getState() {
    return {
      ...this.state,
      completedTargetIds: [...this.completedTargetIds],
    } satisfies RestaurantRuntimeState;
  }

  getMenuActions(): readonly WorldInteractionMenuAction[] {
    return this.menuOrder
      .map((targetId) => this.targetById.get(targetId))
      .filter((target): target is RestaurantRuntimeTarget => Boolean(target))
      .map((target) => {
        const pending = Array.from(this.plans.values()).some((plan) => plan.targetId === target.id);
        const completed = this.completedTargetIds.has(target.id);
        return {
          id: target.id,
          label: target.label,
          kind: target.kind,
          active: this.state.activeTargetId === target.id,
          pending,
          completed,
          disabled: target.kind === "hotspot" && completed,
        };
      });
  }

  setKeyboardDirection(direction: MovementDirection, active: boolean) {
    if (active) this.pressedDirections.add(direction);
    else this.pressedDirections.delete(direction);
  }

  async requestGroundMove(goal: Vector3) {
    if (this.currentAction) return false;
    this.conversationOpened = false;
    const boundedGoal: Vector3 = [
      clamp(goal[0], this.definition.walkBounds.minX, this.definition.walkBounds.maxX),
      this.state.position[1],
      clamp(goal[2], this.definition.walkBounds.minZ, this.definition.walkBounds.maxZ),
    ];
    const path = await this.navigation.planPath({
      start: this.state.position,
      goal: boundedGoal,
    });
    this.pathFollower.teleport(this.state.position);
    this.pathFollower.setPath(path);
    this.activeMovementMode = "ground";
    this.emitNavigationRequested(path, boundedGoal);
    this.setHint("Movendo pelo restaurante.");
    this.syncState();
    return true;
  }

  async queueTarget(targetId: string) {
    const target = this.targetById.get(targetId);
    if (!target) return false;
    const response = this.interactionController.request({
      interactionId: target.interactionId,
      actorId: "consultant",
      targetId: target.id,
    });
    if (!response.accepted) {
      this.setHint("Essa interação não está disponível agora.", "warning");
      this.syncState();
      return false;
    }
    this.plans.set(response.entry.queueId, {
      queueId: response.entry.queueId,
      targetId: target.id,
      interactionId: target.interactionId,
      label: target.label,
      destination: target.position,
      autoOpenConversation: target.autoOpenConversation,
    });
    this.events?.emit("interaction:queued", {
      queueId: response.entry.queueId,
      interactionId: target.interactionId,
      actorId: "consultant",
      targetId: target.id,
    });
    this.setHint(`${target.label} entrou na fila.`);
    this.syncState();
    await this.startNextQueuedAction();
    return true;
  }

  confirmConversation() {
    if (!this.state.nearMarina) return false;
    this.openConversation();
    this.syncState();
    return true;
  }

  update(deltaSeconds: number) {
    if (!this.state.firstInteractiveFrameMs) {
      const firstInteractiveFrameMs = Math.round(this.now() - this.startedAt);
      this.state = { ...this.state, firstInteractiveFrameMs };
      this.events?.emit("scene:first-interactive-frame", {
        sceneId: "restaurant",
        firstInteractiveFrameMs,
      });
    }

    this.profiler.recordFrame(deltaSeconds * 1000);
    if (this.currentAction) {
      const stepResult = this.pathFollower.step(deltaSeconds);
      this.applyPathState(stepResult.state.position, stepResult.state.headingRadians, stepResult.state.moving);
      if (stepResult.state.completed) {
        this.completeCurrentAction();
      }
    } else if (this.activeMovementMode === "ground") {
      const stepResult = this.pathFollower.step(deltaSeconds);
      this.applyPathState(stepResult.state.position, stepResult.state.headingRadians, stepResult.state.moving);
      if (stepResult.state.completed) {
        this.activeMovementMode = "none";
        this.setHint(this.state.nearMarina
          ? "Marina está pronta. Escolha uma condução no painel de conversa."
          : "Selecione outra pista ou clique no piso para mover.");
      }
    } else {
      this.applyKeyboardMovement(deltaSeconds);
    }

    this.syncState();
  }

  private applyKeyboardMovement(deltaSeconds: number) {
    if (this.pressedDirections.size === 0) {
      this.applyPathState(this.state.position, this.state.headingRadians, false);
      return;
    }
    const directionX = (this.pressedDirections.has("right") ? 1 : 0) - (this.pressedDirections.has("left") ? 1 : 0);
    const directionZ = (this.pressedDirections.has("back") ? 1 : 0) - (this.pressedDirections.has("forward") ? 1 : 0);
    const length = Math.hypot(directionX, directionZ);
    if (length === 0) {
      this.applyPathState(this.state.position, this.state.headingRadians, false);
      return;
    }
    this.conversationOpened = false;
    const normalizedX = directionX / length;
    const normalizedZ = directionZ / length;
    const speed = getCameraPreset("follow").maxDistance;
    const nextPosition: Vector3 = [
      clamp(this.state.position[0] + normalizedX * speed * deltaSeconds, this.definition.walkBounds.minX, this.definition.walkBounds.maxX),
      this.state.position[1],
      clamp(this.state.position[2] + normalizedZ * speed * deltaSeconds, this.definition.walkBounds.minZ, this.definition.walkBounds.maxZ),
    ];
    this.applyPathState(nextPosition, Math.atan2(normalizedX, normalizedZ), true);
  }

  private applyPathState(position: Vector3, headingRadians: number, moving: boolean) {
    this.state = {
      ...this.state,
      position,
      headingRadians,
      moving,
    };
  }

  private getMarinaPosition() {
    return this.targetById.get(this.definition.marinaTargetId)?.position;
  }

  private syncState() {
    const marinaPosition = this.getMarinaPosition();
    const nearMarina = marinaPosition ? distanceBetween(this.state.position, marinaPosition) <= 1.85 : false;
    const cameraPresetId: CameraPresetId = this.conversationOpened || this.currentAction?.targetId === this.definition.marinaTargetId || nearMarina
      ? "conversation"
      : "follow";
    const focusTarget = this.currentAction?.targetId
      ? this.targetById.get(this.currentAction.targetId)?.lookAt ?? this.targetById.get(this.currentAction.targetId)?.position
      : marinaPosition;
    this.state = {
      ...this.state,
      nearMarina,
      queueSize: this.plans.size,
      activeTargetId: this.currentAction?.targetId,
      cameraPresetId,
      cameraPose: createCameraPose(this.cameraDirector, this.state.position, this.state.headingRadians, cameraPresetId, focusTarget),
      showConversationAction: nearMarina && !this.currentAction,
      completedTargetIds: [...this.completedTargetIds],
    };

    if (this.lastPresetId !== this.state.cameraPresetId) {
      this.lastPresetId = this.state.cameraPresetId;
      this.events?.emit("camera:preset-changed", {
        sceneId: "restaurant",
        presetId: this.state.cameraPresetId,
        targetId: this.state.activeTargetId,
      });
    }

    const positionChanged = distanceBetween(this.lastPosition, this.state.position) > 0.001;
    if (positionChanged || this.lastMovementState !== this.state.moving) {
      this.lastPosition = this.state.position;
      this.lastMovementState = this.state.moving;
      this.events?.emit("character:moved", {
        characterId: "consultant",
        position: this.state.position,
        moving: this.state.moving,
      });
    }
  }

  private setHint(message: string, emphasis: "info" | "warning" | "success" = "info") {
    if (this.lastHint === message && this.lastHintEmphasis === emphasis) return;
    this.lastHint = message;
    this.lastHintEmphasis = emphasis;
    this.events?.emit("overlay:hint", {
      message,
      emphasis,
    });
  }

  private openConversation() {
    this.conversationOpened = true;
    this.setHint("Marina está pronta. Escolha uma condução no painel de conversa.", "success");
    this.onMarinaReady?.();
  }

  private emitNavigationRequested(
    path: NavigationPath,
    goal: Vector3,
    targetId?: string,
    interactionId?: string,
    queueId?: string
  ) {
    this.events?.emit("navigation:requested", {
      characterId: "consultant",
      from: this.state.position,
      goal,
      strategy: path.strategy,
      reachable: path.reachable,
      targetId,
      interactionId,
      queueId,
    });
  }

  private emitNavigationCompleted(targetId?: string, interactionId?: string, queueId?: string) {
    this.events?.emit("navigation:completed", {
      characterId: "consultant",
      position: this.state.position,
      targetId,
      interactionId,
      queueId,
    });
  }

  private async startNextQueuedAction() {
    if (this.currentAction || this.planning) return;
    const next = this.interactionController.claimNext();
    if (!next) {
      this.syncState();
      return;
    }
    const plan = this.plans.get(next.queueId);
    if (!plan) {
      this.interactionController.settle(next.queueId, "cancelled");
      return;
    }
    this.planning = true;
    try {
      const path = await this.navigation.planPath({
        start: this.state.position,
        goal: plan.destination,
      });
      this.currentAction = plan;
      this.pathFollower.teleport(this.state.position);
      this.pathFollower.setPath(path);
      this.activeMovementMode = "queued";
      this.events?.emit("interaction:started", {
        queueId: plan.queueId,
        interactionId: plan.interactionId,
        actorId: "consultant",
        targetId: plan.targetId,
      });
      this.emitNavigationRequested(path, plan.destination, plan.targetId, plan.interactionId, plan.queueId);
      this.setHint(`Aproximando-se de ${plan.label}...`);
      this.syncState();
    } finally {
      this.planning = false;
    }
  }

  private completeCurrentAction() {
    const plan = this.currentAction;
    if (!plan) return;
    this.emitNavigationCompleted(plan.targetId, plan.interactionId, plan.queueId);
    this.interactionController.settle(plan.queueId, "completed");
    this.events?.emit("interaction:completed", {
      queueId: plan.queueId,
      interactionId: plan.interactionId,
      actorId: "consultant",
      outcome: "completed",
      targetId: plan.targetId,
    });

    if (plan.targetId === this.definition.marinaTargetId) {
      if (plan.autoOpenConversation) {
        this.openConversation();
      } else {
        this.setHint("Marina está pronta. Escolha uma condução no painel de conversa.", "success");
      }
    } else {
      this.completedTargetIds.add(plan.targetId);
      this.onClueDiscovered?.(plan.targetId);
      this.setHint(`${plan.label}: pista registrada no runtime.`, "success");
    }

    this.plans.delete(plan.queueId);
    this.currentAction = undefined;
    this.activeMovementMode = "none";
    this.syncState();
    void this.startNextQueuedAction();
  }
}

function loadPlayCanvasResource<TResource>(
  app: PlayCanvasApplication,
  url: string,
  type: "container" | "texture"
) {
  return new Promise<TResource>((resolve, reject) => {
    app.assets.loadFromUrl(url, type, (error, asset) => {
      if (error || !asset?.resource) {
        reject(new Error(error || `Unable to load ${url}`));
        return;
      }
      resolve(asset.resource as TResource);
    });
  });
}

const animationLayerByEntity = new WeakMap<PlayCanvasEntity, Map<string, string>>();

function configureAnimStateGraph(
  entity: PlayCanvasEntity,
  assets: import("playcanvas").Asset[],
  manifest: GameAssetManifest
) {
  const clips = resolveRuntimeAnimationMap(manifest);
  const layers = [
    { name: "locomotion", clips: [clips.idle, clips.walk].filter((clip): clip is string => Boolean(clip)) },
    { name: "upperBody", clips: [clips.listen, clips.talkNeutral, clips.talkExplain].filter((clip): clip is string => Boolean(clip)) },
    { name: "reactions", clips: [clips.reactPositive, clips.reactConcerned].filter((clip): clip is string => Boolean(clip)) },
  ].filter((layer) => layer.clips.length > 0);
  if (layers.length === 0) return false;

  entity.addComponent("anim", { activate: true });
  if (!entity.anim) return false;
  entity.anim.loadStateGraph({
    layers: layers.map((layer) => ({
      name: layer.name,
      states: [
        { name: "START", speed: 1 },
        ...layer.clips.map((clip, index) => ({ name: clip, speed: 1, loop: true, defaultState: index === 0 })),
      ],
      transitions: [{ from: "START", to: layer.clips[0] }],
    })),
    parameters: {},
  });

  const assetByName = new Map(assets.map((asset) => [asset.name, asset]));
  const layerByClip = new Map<string, string>();
  for (const layer of layers) {
    for (const clip of layer.clips) {
      const asset = assetByName.get(clip);
      if (!asset?.resource) continue;
      entity.anim.assignAnimation(clip, asset.resource as import("playcanvas").AnimTrack, layer.name, 1, true);
      layerByClip.set(clip, layer.name);
    }
  }
  animationLayerByEntity.set(entity, layerByClip);
  return layerByClip.size > 0;
}

function playAnimation(entity: PlayCanvasEntity, clip: string, blendTime = 0.18) {
  const layerName = animationLayerByEntity.get(entity)?.get(clip);
  const layer = layerName ? entity.anim?.findAnimationLayer(layerName) : null;
  if (layer) {
    layer.transition(clip, blendTime);
    return;
  }
  const animation = entity.animation;
  if (!animation || !animation.animations[clip]) return;
  animation.loop = true;
  animation.play(clip, blendTime);
}

class RestaurantRuntimeSceneHandle implements RestaurantRuntimeScene {
  private readonly listeners = new Set<(snapshot: RestaurantSceneSnapshot) => void>();
  private readonly controller: RestaurantRuntimeController;
  private readonly app: PlayCanvasApplication;
  private readonly camera: PlayCanvasEntity;
  private readonly consultant: PlayCanvasEntity;
  private readonly marina: PlayCanvasEntity;
  private readonly animations: ReturnType<typeof resolveRuntimeAnimationMap>;
  private readonly collisionSurfaces: readonly PlayCanvasCollisionSurface[];
  private readonly pc: PlayCanvasModule;
  private readonly disposeKeyboardListeners: () => void;
  private readonly updateHandler: (deltaSeconds: number) => void;
  private lastSnapshotSignature = "";
  private lastMovementAnimation = "";
  private marinaVisualClip: string | null = null;
  private marinaVisualClipUntil = 0;
  private destroyed = false;

  constructor(options: {
    app: PlayCanvasApplication;
    camera: PlayCanvasEntity;
    consultant: PlayCanvasEntity;
    marina: PlayCanvasEntity;
    controller: RestaurantRuntimeController;
    manifest: GameAssetManifest;
    collisionSurfaces: readonly PlayCanvasCollisionSurface[];
    pc: PlayCanvasModule;
  }) {
    this.app = options.app;
    this.camera = options.camera;
    this.consultant = options.consultant;
    this.marina = options.marina;
    this.controller = options.controller;
    this.collisionSurfaces = options.collisionSurfaces;
    this.pc = options.pc;
    this.animations = resolveRuntimeAnimationMap(options.manifest);
    const keyDirection = (key: string): MovementDirection | null => ({
      w: "forward",
      arrowup: "forward",
      s: "back",
      arrowdown: "back",
      a: "left",
      arrowleft: "left",
      d: "right",
      arrowright: "right",
    })[key.toLowerCase()] as MovementDirection | undefined ?? null;

    const keyDown = (event: KeyboardEvent) => {
      const direction = keyDirection(event.key);
      if (!direction) return;
      event.preventDefault();
      this.controller.setKeyboardDirection(direction, true);
    };
    const keyUp = (event: KeyboardEvent) => {
      const direction = keyDirection(event.key);
      if (!direction) return;
      this.controller.setKeyboardDirection(direction, false);
    };
    window.addEventListener("keydown", keyDown, { passive: false });
    window.addEventListener("keyup", keyUp);
    this.disposeKeyboardListeners = () => {
      window.removeEventListener("keydown", keyDown);
      window.removeEventListener("keyup", keyUp);
    };

    this.updateHandler = (deltaSeconds) => {
      this.controller.update(deltaSeconds);
      const state = this.controller.getState();
      this.consultant.setPosition(...state.position);
      this.consultant.setEulerAngles(0, state.headingRadians * 180 / Math.PI, 0);

      const movementAnimation = state.moving ? this.animations.walk ?? this.animations.idle ?? "walk" : this.animations.idle ?? "idle";
      if (this.lastMovementAnimation !== movementAnimation) {
        playAnimation(this.consultant, movementAnimation, this.lastMovementAnimation ? 0.14 : 0);
        this.lastMovementAnimation = movementAnimation;
      }
      const marinaClip = this.marinaVisualClip && performance.now() < this.marinaVisualClipUntil
        ? this.marinaVisualClip
        : state.cameraPresetId === "conversation"
          ? this.animations.listen ?? this.animations.idle ?? "idle"
          : this.animations.idle ?? "idle";
      playAnimation(this.marina, marinaClip, 0.12);

      this.camera.setPosition(...state.cameraPose.position);
      this.camera.lookAt(...state.cameraPose.target);
      this.publishIfChanged();
    };

    this.app.on("update", this.updateHandler);
    this.publishIfChanged(true);
  }

  subscribe(listener: (snapshot: RestaurantSceneSnapshot) => void) {
    this.listeners.add(listener);
    listener(this.getSnapshot());
    return () => {
      this.listeners.delete(listener);
    };
  }

  getSnapshot(): RestaurantSceneSnapshot {
    const state = this.controller.getState();
    return {
      cameraPresetId: state.cameraPresetId,
      nearMarina: state.nearMarina,
      activeTargetId: state.activeTargetId,
      queueSize: state.queueSize,
      firstInteractiveFrameMs: state.firstInteractiveFrameMs,
      debugPrototype: state.debugPrototype,
      moving: state.moving,
      menuActions: this.controller.getMenuActions(),
      showConversationAction: state.showConversationAction,
    };
  }

  async requestGroundMoveFromCanvasPoint(point: {
    clientX: number;
    clientY: number;
    rect: Pick<DOMRect, "left" | "top" | "width" | "height">;
  }) {
    const definition = this.controller.getDefinition();
    const camera = this.camera.camera;
    if (!camera) return false;
    const screenX = clamp(point.clientX - point.rect.left, 0, point.rect.width);
    const screenY = clamp(point.clientY - point.rect.top, 0, point.rect.height);
    const near = camera.screenToWorld(screenX, screenY, camera.nearClip);
    const far = camera.screenToWorld(screenX, screenY, camera.farClip);
    const floorY = this.controller.getState().position[1];
    const direction = far.clone().sub(near).normalize();
    const ray = new this.pc.Ray(near, direction);
    let hitPoint: import("playcanvas").Vec3 | null = null;
    let nearestDistance = Number.POSITIVE_INFINITY;
    for (const surface of this.collisionSurfaces) {
      if (!surface.bounds.intersectsRay(ray)) continue;
      for (const triangle of surface.triangles) {
        const candidate = new this.pc.Vec3();
        if (!triangle.intersectsRay(ray, candidate)) continue;
        const distance = near.distance(candidate);
        if (distance >= nearestDistance) continue;
        nearestDistance = distance;
        hitPoint = candidate;
      }
    }

    if (!hitPoint) {
      if (!definition.debugPrototype || this.collisionSurfaces.length > 0) return false;
      const verticalDelta = far.y - near.y;
      if (Math.abs(verticalDelta) < 1e-5) return false;
      const rayDistance = (floorY - near.y) / verticalDelta;
      if (rayDistance < 0 || rayDistance > 1) return false;
      hitPoint = near.clone().lerp(near, far, rayDistance);
    }
    const goal: Vector3 = [
      clamp(hitPoint.x, definition.walkBounds.minX, definition.walkBounds.maxX),
      floorY,
      clamp(hitPoint.z, definition.walkBounds.minZ, definition.walkBounds.maxZ),
    ];
    const accepted = await this.controller.requestGroundMove(goal);
    this.publishIfChanged(true);
    return accepted;
  }

  async queueTarget(targetId: string) {
    const accepted = await this.controller.queueTarget(targetId);
    this.publishIfChanged(true);
    return accepted;
  }

  confirmConversation() {
    const confirmed = this.controller.confirmConversation();
    this.publishIfChanged(true);
    return confirmed;
  }

  applyVisualCommand(command: SceneVisualCommand) {
    if (command.type === "focusNpc" && command.npcId === "marina-rocha") {
      void this.controller.queueTarget(command.npcId);
      return;
    }
    if (command.type === "inspectClue") {
      void this.controller.queueTarget(command.clueId);
      return;
    }
    if (command.type === "npcReaction") {
      this.marinaVisualClip = command.reaction === "positive"
        ? this.animations.reactPositive ?? this.animations.talkNeutral ?? this.animations.idle ?? "idle"
        : command.reaction === "concerned" || command.reaction === "defensive"
          ? this.animations.reactConcerned ?? this.animations.listen ?? this.animations.idle ?? "idle"
          : this.animations.idle ?? "idle";
      this.marinaVisualClipUntil = performance.now() + 1600;
      return;
    }
    if (command.type === "speaker") {
      this.marinaVisualClip = command.speaker === "npc"
        ? this.animations.talkNeutral ?? this.animations.idle ?? "idle"
        : this.animations.listen ?? this.animations.idle ?? "idle";
      this.marinaVisualClipUntil = performance.now() + 1200;
      return;
    }
    if (command.type === "setCamera" && command.preset.startsWith("dialogue")) {
      this.controller.confirmConversation();
      return;
    }
    if (command.type === "exitDialogue") {
      this.marinaVisualClip = this.animations.idle ?? "idle";
      this.marinaVisualClipUntil = performance.now() + 300;
    }
  }

  destroy() {
    if (this.destroyed) return;
    this.destroyed = true;
    this.app.off("update", this.updateHandler);
    this.disposeKeyboardListeners();
    this.controller.dispose();
  }

  private publishIfChanged(force = false) {
    const snapshot = this.getSnapshot();
    const signature = JSON.stringify([
      snapshot.cameraPresetId,
      snapshot.nearMarina,
      snapshot.activeTargetId ?? "",
      snapshot.queueSize,
      snapshot.firstInteractiveFrameMs ?? "",
      snapshot.debugPrototype,
      snapshot.moving,
      snapshot.showConversationAction,
      snapshot.menuActions.map((item) => `${item.id}:${item.pending}:${item.completed}:${item.active}:${item.disabled}`),
    ]);
    if (!force && signature === this.lastSnapshotSignature) return;
    this.lastSnapshotSignature = signature;
    this.listeners.forEach((listener) => listener(snapshot));
  }
}

export type PlayCanvasRuntimeAsset = PlayCanvasContainer | PlayCanvasTexture | Uint8Array;

function instantiateSceneAsset(asset: PlayCanvasRuntimeAsset | undefined, options: {
  castShadows?: boolean;
  receiveShadows?: boolean;
}) {
  if (asset && !(asset instanceof Uint8Array) && "instantiateRenderEntity" in asset) {
    return asset.instantiateRenderEntity(options);
  }
  return null;
}

function buildCollisionSurfaces(pc: PlayCanvasModule, meshInstances: readonly PlayCanvasMeshInstance[]) {
  return meshInstances.flatMap<PlayCanvasCollisionSurface>((meshInstance) => {
    const positions: number[] = [];
    const vertexCount = meshInstance.mesh.getPositions(positions);
    if (vertexCount < 3) return [];

    const indices: number[] = [];
    const indexCount = meshInstance.mesh.getIndices(indices);
    const triangleIndices = indexCount > 0
      ? indices.slice(0, indexCount)
      : Array.from({ length: vertexCount }, (_, index) => index);
    const worldTransform = meshInstance.node.getWorldTransform();
    const triangles: import("playcanvas").Tri[] = [];

    for (let index = 0; index + 2 < triangleIndices.length; index += 3) {
      const vertices = triangleIndices.slice(index, index + 3).map((vertexIndex) => {
        const offset = vertexIndex * 3;
        return worldTransform.transformPoint(new pc.Vec3(
          positions[offset] ?? 0,
          positions[offset + 1] ?? 0,
          positions[offset + 2] ?? 0
        ));
      });
      triangles.push(new pc.Tri(vertices[0], vertices[1], vertices[2]));
    }

    return triangles.length > 0 ? [{ bounds: meshInstance.aabb, triangles }] : [];
  });
}

function createLightRig(pc: PlayCanvasModule, app: PlayCanvasApplication, quality: RuntimeQualityProfile) {
  const keyLight = new pc.Entity("restaurant-key-light");
  keyLight.addComponent("light", {
    type: "directional",
    color: new pc.Color(1, 0.78, 0.56),
    intensity: 1.35,
    castShadows: quality === "high",
    shadowResolution: 1024,
  });
  keyLight.setEulerAngles(42, 32, 0);
  app.root.addChild(keyLight);

  const fillLight = new pc.Entity("restaurant-fill-light");
  fillLight.addComponent("light", {
    type: "omni",
    color: new pc.Color(0.12, 0.72, 0.82),
    intensity: 0.85,
    range: 14,
  });
  fillLight.setPosition(2, 3.5, 2);
  app.root.addChild(fillLight);
}

export function createRestaurantPlayCanvasEngineAdapter(options: {
  pc: PlayCanvasModule;
  reducedMotion: boolean;
  allowDebugPrototype?: boolean;
  events?: RuntimeEventBus<GamingRuntimeEventMap>;
  profiler?: RuntimeProfiler;
  onMarinaReady: () => void;
  onClueDiscovered?: (clueId: string) => void;
}): PlayCanvasEngineAdapter<PlayCanvasApplication, PlayCanvasRuntimeAsset, RestaurantRuntimeScene> {
  const { pc } = options;
  let appRef: PlayCanvasApplication | null = null;

  return {
    createApplication(target, { quality }) {
      const app = new pc.Application(target as HTMLCanvasElement, {
        graphicsDeviceOptions: {
          alpha: false,
          antialias: quality !== "economy",
          powerPreference: "high-performance",
        },
      });
      app.setCanvasFillMode(pc.FILLMODE_NONE);
      app.setCanvasResolution(pc.RESOLUTION_AUTO);
      app.scene.ambientLight = new pc.Color(0.16, 0.19, 0.22);
      appRef = app;
      return app;
    },
    loadAsset(descriptor: RuntimeAssetDescriptor) {
      if (!appRef) {
        throw new Error("PlayCanvas application is not ready yet.");
      }
      if (descriptor.kind === "navmesh") {
        return fetch(descriptor.uri, { cache: "force-cache" }).then(async (response) => {
          if (!response.ok) throw new Error(`Unable to load ${descriptor.uri}`);
          return new Uint8Array(await response.arrayBuffer());
        });
      }
      const type = descriptor.kind === "environment" || descriptor.kind === "lightmap" ? "texture" : "container";
      return loadPlayCanvasResource(appRef, descriptor.uri, type);
    },
    async createScene(input) {
      const app = input.app;
      const camera = new pc.Entity("third-person-camera");
      camera.addComponent("camera", {
        clearColor: new pc.Color(0.012, 0.035, 0.055),
        fov: 53,
        nearClip: 0.1,
        farClip: 80,
      });
      if (camera.camera) camera.camera.toneMapping = pc.TONEMAP_ACES;
      app.root.addChild(camera);

      createLightRig(pc, app, input.quality);

      const sceneAssetId = input.assets.has("restaurant:scene:mobile")
        ? "restaurant:scene:mobile"
        : "restaurant:scene:desktop";
      const sceneAsset = input.assets.get(sceneAssetId);
      if (!sceneAsset) {
        throw new Error(`Approved restaurant bundle is missing: ${sceneAssetId}`);
      }
      const shellEntity = instantiateSceneAsset(sceneAsset, {
        castShadows: input.quality !== "economy",
        receiveShadows: true,
      });
      if (!shellEntity) throw new Error(`Invalid restaurant scene bundle: ${sceneAssetId}`);
      app.root.addChild(shellEntity);

      const propsEntity = instantiateSceneAsset(input.assets.get("restaurant:props") as PlayCanvasRuntimeAsset, {
        castShadows: input.quality !== "economy",
        receiveShadows: true,
      });
      if (propsEntity) app.root.addChild(propsEntity);

      const collisionEntity = instantiateSceneAsset(input.assets.get("restaurant:collision") as PlayCanvasRuntimeAsset, {
        castShadows: false,
        receiveShadows: false,
      });
      if (!collisionEntity) throw new Error("Approved restaurant collision bundle is missing or invalid.");
      collisionEntity.name = "restaurant-collision-proxy";
      app.root.addChild(collisionEntity);
      const collisionMeshInstances = (collisionEntity.findComponents("render") as PlayCanvasRenderComponent[])
        .flatMap((component) => Array.from(component.meshInstances));
      collisionMeshInstances.forEach((meshInstance) => {
        meshInstance.visible = false;
        meshInstance.castShadow = false;
      });
      const collisionSurfaces = buildCollisionSurfaces(pc, collisionMeshInstances);
      if (collisionSurfaces.length === 0) throw new Error("Restaurant collision bundle has no triangle surfaces.");

      const environmentAsset = input.assets.get("restaurant:environment");
      if (environmentAsset && !("instantiateRenderEntity" in environmentAsset)) {
        app.scene.skybox = pc.EnvLighting.generateSkyboxCubemap(environmentAsset as PlayCanvasTexture, input.quality === "high" ? 256 : 128);
      }

      const definition = createRestaurantRuntimeDefinition(input.manifest, {
        allowDebugPrototype: options.allowDebugPrototype,
      });

      const consultantAsset = input.assets.get("restaurant:character:consultant") as PlayCanvasContainer;
      const marinaAsset = input.assets.get("restaurant:character:marina") as PlayCanvasContainer;
      const consultant = consultantAsset.instantiateRenderEntity({ castShadows: true, receiveShadows: true });
      consultant.name = "consultant-mobimedical";
      consultant.setPosition(...definition.spawnPosition);
      consultant.setEulerAngles(0, 180, 0);
      consultant.setLocalScale(0.68, 0.68, 0.68);
      if (!configureAnimStateGraph(consultant, consultantAsset.animations, input.manifest) && process.env.NODE_ENV !== "production") {
        consultant.addComponent("animation", { assets: consultantAsset.animations, activate: false, loop: true });
      }
      app.root.addChild(consultant);

      const marinaTarget = definition.targets.find((target) => target.id === definition.marinaTargetId);
      const marina = marinaAsset.instantiateRenderEntity({ castShadows: true, receiveShadows: true });
      marina.name = "marina-rocha";
      marina.setPosition(...(marinaTarget?.position ?? restaurantMarinaSpawn));
      marina.setLocalScale(0.9, 0.9, 0.9);
      if (!configureAnimStateGraph(marina, marinaAsset.animations, input.manifest) && process.env.NODE_ENV !== "production") {
        marina.addComponent("animation", { assets: marinaAsset.animations, activate: false, loop: true });
      }
      app.root.addChild(marina);

      const navMeshData = input.assets.get("restaurant:navmesh");
      const navMesh = navMeshData instanceof Uint8Array
        ? await RecastNavigationService.fromData(navMeshData)
        : undefined;
      const controller = new RestaurantRuntimeController({
        manifest: input.manifest,
        reducedMotion: options.reducedMotion,
        allowDebugPrototype: options.allowDebugPrototype,
        events: options.events,
        profiler: options.profiler,
        onMarinaReady: options.onMarinaReady,
        onClueDiscovered: options.onClueDiscovered,
        navMesh,
      });

      return new RestaurantRuntimeSceneHandle({
        app,
        camera,
        consultant,
        marina,
        controller,
        manifest: input.manifest,
        collisionSurfaces,
        pc,
      });
    },
    destroyScene(scene) {
      scene.destroy();
    },
  };
}
