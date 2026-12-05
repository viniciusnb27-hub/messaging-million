import type { NavigationMeshAdapter, NavigationMeshRequest } from "./types";

type RecastVector3 = { x: number; y: number; z: number };

type RecastNavMesh = {
  destroy(): void;
};

type RecastQuery = {
  computePath(start: RecastVector3, end: RecastVector3, options?: { halfExtents?: RecastVector3 }): {
    success: boolean;
    path: RecastVector3[];
  };
  destroy(): void;
};

type RecastModule = {
  init(): Promise<void>;
  importNavMesh(data: Uint8Array): { navMesh: RecastNavMesh };
  NavMeshQuery: new (navMesh: RecastNavMesh) => RecastQuery;
};

let recastInitialization: Promise<RecastModule> | null = null;

async function loadRecast() {
  recastInitialization ??= import("@recast-navigation/core").then(async (module) => {
    await module.init();
    return module as unknown as RecastModule;
  });
  return recastInitialization;
}

function toRecast([x, y, z]: NavigationMeshRequest["start"]): RecastVector3 {
  return { x, y, z };
}

export class RecastNavigationService implements NavigationMeshAdapter {
  private constructor(
    private readonly navMesh: RecastNavMesh,
    private readonly query: RecastQuery
  ) {}

  static async fromUrl(navMeshUrl: string, signal?: AbortSignal) {
    const [recast, response] = await Promise.all([
      loadRecast(),
      fetch(navMeshUrl, { signal, cache: "force-cache" }),
    ]);
    if (!response.ok) {
      throw new Error(`Navmesh unavailable (${response.status}).`);
    }
    return RecastNavigationService.fromData(new Uint8Array(await response.arrayBuffer()), recast);
  }

  static async fromData(data: Uint8Array, initializedModule?: RecastModule) {
    const recast = initializedModule ?? await loadRecast();
    const { navMesh } = recast.importNavMesh(data);
    return new RecastNavigationService(navMesh, new recast.NavMeshQuery(navMesh));
  }

  findPath(request: NavigationMeshRequest) {
    const result = this.query.computePath(toRecast(request.start), toRecast(request.goal), {
      halfExtents: {
        x: Math.max(0.5, request.agentRadius ?? 0.45),
        y: Math.max(1, (request.agentRadius ?? 0.45) * 2),
        z: Math.max(0.5, request.agentRadius ?? 0.45),
      },
    });
    if (!result.success || result.path.length < 2) return null;
    return result.path.map(({ x, y, z }) => [x, y, z] as const);
  }

  dispose() {
    this.query.destroy();
    this.navMesh.destroy();
  }
}
