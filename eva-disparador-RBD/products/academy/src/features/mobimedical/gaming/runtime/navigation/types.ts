export type Vector3 = readonly [number, number, number];

export type NavigationStrategy = "navmesh" | "waypoints" | "direct";

export type NavigationPath = {
  points: readonly Vector3[];
  distance: number;
  strategy: NavigationStrategy;
  reachable: boolean;
};

export type NavigationWaypoint = {
  id: string;
  position: Vector3;
  neighbors: readonly string[];
};

export type NavigationGraph = {
  waypoints: readonly NavigationWaypoint[];
  snapDistance?: number;
};

export type NavigationRequest = {
  start: Vector3;
  goal: Vector3;
  agentRadius?: number;
  maxSnapDistance?: number;
  graph?: NavigationGraph;
};

export type NavigationMeshRequest = Omit<NavigationRequest, "graph">;

export interface NavigationMeshAdapter {
  findPath(request: NavigationMeshRequest): Promise<readonly Vector3[] | null> | readonly Vector3[] | null;
}

export type NavigationServiceOptions = {
  navMesh?: NavigationMeshAdapter;
  graph?: NavigationGraph;
  defaultSnapDistance?: number;
};

export type NavigationAgentState = {
  position: Vector3;
  headingRadians: number;
  remainingDistance: number;
  waypointIndex: number;
  moving: boolean;
  completed: boolean;
};
