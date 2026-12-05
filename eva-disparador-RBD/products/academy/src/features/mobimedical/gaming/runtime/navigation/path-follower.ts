import type { NavigationAgentState, NavigationPath, Vector3 } from "./types";

export type PathFollowerOptions = {
  speedUnitsPerSecond: number;
  arrivalThreshold?: number;
};

export type PathFollowerStepResult = {
  state: NavigationAgentState;
  traversedDistance: number;
  reachedWaypoint: boolean;
};

function distanceBetween(a: Vector3, b: Vector3) {
  return Math.hypot(a[0] - b[0], a[1] - b[1], a[2] - b[2]);
}

function moveTowards(current: Vector3, target: Vector3, distance: number): Vector3 {
  const deltaX = target[0] - current[0];
  const deltaY = target[1] - current[1];
  const deltaZ = target[2] - current[2];
  const length = Math.hypot(deltaX, deltaY, deltaZ);
  if (length === 0 || distance >= length) return target;
  const ratio = distance / length;
  return [
    current[0] + deltaX * ratio,
    current[1] + deltaY * ratio,
    current[2] + deltaZ * ratio,
  ];
}

function measureRemainingDistance(position: Vector3, points: readonly Vector3[], waypointIndex: number) {
  if (points.length === 0 || waypointIndex >= points.length) return 0;
  let remaining = distanceBetween(position, points[waypointIndex]);
  for (let index = waypointIndex + 1; index < points.length; index += 1) {
    remaining += distanceBetween(points[index - 1], points[index]);
  }
  return remaining;
}

function toHeadingRadians(from: Vector3, to: Vector3) {
  return Math.atan2(to[0] - from[0], to[2] - from[2]);
}

export class PathFollower {
  private readonly speedUnitsPerSecond: number;
  private readonly arrivalThreshold: number;
  private points: readonly Vector3[] = [];
  private position: Vector3;
  private headingRadians = 0;
  private waypointIndex = 0;

  constructor(initialPosition: Vector3, options: PathFollowerOptions) {
    this.position = initialPosition;
    this.speedUnitsPerSecond = Math.max(0, options.speedUnitsPerSecond);
    this.arrivalThreshold = options.arrivalThreshold ?? 0.05;
  }

  setPath(path: NavigationPath | readonly Vector3[]) {
    this.points = "points" in path ? path.points : path;
    this.waypointIndex = this.points.length > 1 ? 1 : this.points.length;
    if (this.points.length > 1) {
      this.headingRadians = toHeadingRadians(this.position, this.points[this.waypointIndex]);
    }
  }

  stop() {
    this.points = [];
    this.waypointIndex = 0;
  }

  teleport(position: Vector3) {
    this.position = position;
  }

  getState(): NavigationAgentState {
    const completed = this.waypointIndex >= this.points.length;
    return {
      position: this.position,
      headingRadians: this.headingRadians,
      remainingDistance: measureRemainingDistance(this.position, this.points, this.waypointIndex),
      waypointIndex: this.waypointIndex,
      moving: !completed && this.points.length > 0,
      completed,
    };
  }

  step(deltaSeconds: number): PathFollowerStepResult {
    let remainingTravel = Math.max(0, deltaSeconds) * this.speedUnitsPerSecond;
    let traversedDistance = 0;
    let reachedWaypoint = false;

    while (remainingTravel > 0 && this.waypointIndex < this.points.length) {
      const target = this.points[this.waypointIndex];
      const distanceToTarget = distanceBetween(this.position, target);
      if (distanceToTarget <= this.arrivalThreshold) {
        this.position = target;
        this.waypointIndex += 1;
        reachedWaypoint = true;
        continue;
      }

      this.headingRadians = toHeadingRadians(this.position, target);
      const stepDistance = Math.min(distanceToTarget, remainingTravel);
      this.position = moveTowards(this.position, target, stepDistance);
      traversedDistance += stepDistance;
      remainingTravel -= stepDistance;

      if (distanceBetween(this.position, target) <= this.arrivalThreshold) {
        this.position = target;
        this.waypointIndex += 1;
        reachedWaypoint = true;
      }
    }

    return {
      state: {
        ...this.getState(),
        moving: traversedDistance > 0 && this.waypointIndex < this.points.length,
      },
      traversedDistance,
      reachedWaypoint,
    };
  }
}
