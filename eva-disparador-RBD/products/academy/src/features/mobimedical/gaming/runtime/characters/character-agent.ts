import { PathFollower } from "../navigation/path-follower";
import type { NavigationPath, Vector3 } from "../navigation/types";
import type { CharacterDefinition, CharacterSnapshot } from "./types";

function toHeadingRadians(from: Vector3, to: Vector3) {
  return Math.atan2(to[0] - from[0], to[2] - from[2]);
}

export class CharacterAgent {
  private readonly definition: CharacterDefinition;
  private readonly follower: PathFollower;
  private snapshot: CharacterSnapshot;
  private target?: Vector3;

  constructor(definition: CharacterDefinition) {
    this.definition = definition;
    this.follower = new PathFollower(definition.spawn, {
      speedUnitsPerSecond: definition.walkSpeed,
    });
    this.snapshot = {
      id: definition.id,
      position: definition.spawn,
      headingRadians: 0,
      animation: definition.defaultAnimation ?? "idle",
      moving: false,
      interactionRadius: definition.interactionRadius,
    };
  }

  getDefinition() {
    return this.definition;
  }

  getSnapshot() {
    return this.snapshot;
  }

  assignPath(path: NavigationPath) {
    this.target = path.points[path.points.length - 1];
    this.follower.setPath(path);
    if (this.target) {
      this.snapshot = {
        ...this.snapshot,
        headingRadians: toHeadingRadians(this.snapshot.position, this.target),
        target: this.target,
      };
    }
  }

  moveDirect(destination: Vector3) {
    this.assignPath({
      points: [this.snapshot.position, destination],
      distance: Math.hypot(
        destination[0] - this.snapshot.position[0],
        destination[1] - this.snapshot.position[1],
        destination[2] - this.snapshot.position[2]
      ),
      strategy: "direct",
      reachable: true,
    });
  }

  teleport(position: Vector3) {
    this.target = undefined;
    this.follower.teleport(position);
    this.follower.stop();
    this.snapshot = {
      ...this.snapshot,
      position,
      moving: false,
      target: undefined,
    };
  }

  lookAt(target: Vector3) {
    this.snapshot = {
      ...this.snapshot,
      headingRadians: toHeadingRadians(this.snapshot.position, target),
      target,
    };
  }

  setAnimation(animation: CharacterSnapshot["animation"]) {
    this.snapshot = {
      ...this.snapshot,
      animation,
    };
  }

  stop() {
    this.target = undefined;
    this.follower.stop();
    this.snapshot = {
      ...this.snapshot,
      moving: false,
      target: undefined,
    };
  }

  step(deltaSeconds: number) {
    const result = this.follower.step(deltaSeconds);
    this.snapshot = {
      ...this.snapshot,
      position: result.state.position,
      headingRadians: result.state.headingRadians,
      moving: result.state.moving,
      target: result.state.completed ? undefined : this.target,
    };
    return this.snapshot;
  }
}
