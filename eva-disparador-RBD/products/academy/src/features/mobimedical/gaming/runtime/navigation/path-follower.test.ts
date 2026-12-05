import { describe, expect, it } from "vitest";
import { PathFollower } from "./path-follower";

describe("PathFollower", () => {
  it("walks the path over multiple steps and reports completion", () => {
    const follower = new PathFollower([0, 0, 0], { speedUnitsPerSecond: 2 });
    follower.setPath([
      [0, 0, 0],
      [2, 0, 0],
      [2, 0, 2],
    ]);

    const firstStep = follower.step(0.5);
    expect(firstStep.state.position).toEqual([1, 0, 0]);
    expect(firstStep.state.completed).toBe(false);
    expect(firstStep.traversedDistance).toBe(1);

    follower.step(0.5);
    const finalStep = follower.step(1);
    expect(finalStep.state.position).toEqual([2, 0, 2]);
    expect(finalStep.state.completed).toBe(true);
    expect(finalStep.state.remainingDistance).toBe(0);
  });

  it("consumes multiple waypoints in one update when there is enough travel budget", () => {
    const follower = new PathFollower([0, 0, 0], { speedUnitsPerSecond: 10, arrivalThreshold: 0.01 });
    follower.setPath([
      [0, 0, 0],
      [1, 0, 0],
      [1, 0, 1],
      [2, 0, 1],
    ]);

    const result = follower.step(0.35);
    expect(result.reachedWaypoint).toBe(true);
    expect(result.state.position).toEqual([2, 0, 1]);
    expect(result.state.completed).toBe(true);
    expect(result.traversedDistance).toBe(3);
  });
});
