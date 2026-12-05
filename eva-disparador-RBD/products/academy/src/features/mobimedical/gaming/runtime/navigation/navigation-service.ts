import type {
  NavigationGraph,
  NavigationMeshAdapter,
  NavigationPath,
  NavigationRequest,
  NavigationServiceOptions,
  NavigationWaypoint,
  Vector3,
} from "./types";

function distanceBetween(a: Vector3, b: Vector3) {
  return Math.hypot(a[0] - b[0], a[1] - b[1], a[2] - b[2]);
}

function measurePath(points: readonly Vector3[]) {
  let total = 0;
  for (let index = 1; index < points.length; index += 1) {
    total += distanceBetween(points[index - 1], points[index]);
  }
  return total;
}

function samePoint(a: Vector3, b: Vector3, epsilon = 1e-4) {
  return distanceBetween(a, b) <= epsilon;
}

function dedupePoints(points: readonly Vector3[]) {
  const unique: Vector3[] = [];
  for (const point of points) {
    if (unique.length === 0 || !samePoint(unique[unique.length - 1], point)) {
      unique.push(point);
    }
  }
  return unique;
}

function buildPath(points: readonly Vector3[], strategy: NavigationPath["strategy"], reachable: boolean): NavigationPath {
  const normalizedPoints = dedupePoints(points);
  return {
    points: normalizedPoints,
    distance: measurePath(normalizedPoints),
    strategy,
    reachable,
  };
}

function findNearestWaypoint(graph: NavigationGraph, target: Vector3, maxSnapDistance: number) {
  let nearest: NavigationWaypoint | null = null;
  let nearestDistance = Number.POSITIVE_INFINITY;
  for (const waypoint of graph.waypoints) {
    const candidateDistance = distanceBetween(waypoint.position, target);
    if (candidateDistance > maxSnapDistance || candidateDistance >= nearestDistance) {
      continue;
    }
    nearest = waypoint;
    nearestDistance = candidateDistance;
  }
  return nearest;
}

function findWaypointRoute(graph: NavigationGraph, startId: string, goalId: string) {
  if (startId === goalId) return [startId];

  const byId = new Map(graph.waypoints.map((waypoint) => [waypoint.id, waypoint] as const));
  const open = new Set([startId]);
  const cameFrom = new Map<string, string>();
  const gScore = new Map<string, number>([[startId, 0]]);
  const fScore = new Map<string, number>([
    [
      startId,
      distanceBetween(
        byId.get(startId)?.position ?? [0, 0, 0],
        byId.get(goalId)?.position ?? [0, 0, 0]
      ),
    ],
  ]);

  while (open.size > 0) {
    let currentId = "";
    let bestScore = Number.POSITIVE_INFINITY;
    for (const candidateId of open) {
      const candidateScore = fScore.get(candidateId) ?? Number.POSITIVE_INFINITY;
      if (candidateScore < bestScore) {
        bestScore = candidateScore;
        currentId = candidateId;
      }
    }

    if (currentId === goalId) {
      const route = [goalId];
      let walker = goalId;
      while (cameFrom.has(walker)) {
        walker = cameFrom.get(walker)!;
        route.unshift(walker);
      }
      return route;
    }

    open.delete(currentId);
    const current = byId.get(currentId);
    if (!current) continue;

    for (const neighborId of current.neighbors) {
      const neighbor = byId.get(neighborId);
      if (!neighbor) continue;
      const tentativeScore = (gScore.get(currentId) ?? Number.POSITIVE_INFINITY)
        + distanceBetween(current.position, neighbor.position);
      if (tentativeScore >= (gScore.get(neighborId) ?? Number.POSITIVE_INFINITY)) {
        continue;
      }

      cameFrom.set(neighborId, currentId);
      gScore.set(neighborId, tentativeScore);
      fScore.set(neighborId, tentativeScore + distanceBetween(neighbor.position, byId.get(goalId)?.position ?? neighbor.position));
      open.add(neighborId);
    }
  }

  return null;
}

export function buildDirectPath(start: Vector3, goal: Vector3, reachable = true): NavigationPath {
  return buildPath([start, goal], "direct", reachable);
}

export function buildWaypointPath(request: NavigationRequest, graph: NavigationGraph, maxSnapDistance: number): NavigationPath {
  if (graph.waypoints.length === 0) return buildDirectPath(request.start, request.goal, false);

  const startWaypoint = findNearestWaypoint(graph, request.start, maxSnapDistance);
  const goalWaypoint = findNearestWaypoint(graph, request.goal, maxSnapDistance);
  if (!startWaypoint || !goalWaypoint) return buildDirectPath(request.start, request.goal, false);

  const route = findWaypointRoute(graph, startWaypoint.id, goalWaypoint.id);
  if (!route) return buildDirectPath(request.start, request.goal, false);

  const byId = new Map(graph.waypoints.map((waypoint) => [waypoint.id, waypoint] as const));
  const points = [
    request.start,
    ...route.map((waypointId) => byId.get(waypointId)?.position).filter((value): value is Vector3 => value !== undefined),
    request.goal,
  ];
  return buildPath(points, "waypoints", true);
}

export class NavigationService {
  private navMesh?: NavigationMeshAdapter;
  private graph?: NavigationGraph;
  private defaultSnapDistance: number;

  constructor(options: NavigationServiceOptions = {}) {
    this.navMesh = options.navMesh;
    this.graph = options.graph;
    this.defaultSnapDistance = options.defaultSnapDistance ?? 2.5;
  }

  setNavMesh(navMesh?: NavigationMeshAdapter) {
    this.navMesh = navMesh;
  }

  setGraph(graph?: NavigationGraph) {
    this.graph = graph;
  }

  async planPath(request: NavigationRequest): Promise<NavigationPath> {
    if (this.navMesh) {
      const navMeshPath = await this.navMesh.findPath({
        start: request.start,
        goal: request.goal,
        agentRadius: request.agentRadius,
        maxSnapDistance: request.maxSnapDistance,
      });
      if (navMeshPath && navMeshPath.length >= 2) {
        return buildPath(navMeshPath, "navmesh", true);
      }
    }

    const graph = request.graph ?? this.graph;
    if (!graph) return buildDirectPath(request.start, request.goal, true);

    const maxSnapDistance = request.maxSnapDistance ?? graph.snapDistance ?? this.defaultSnapDistance;
    return buildWaypointPath(request, graph, maxSnapDistance);
  }
}
