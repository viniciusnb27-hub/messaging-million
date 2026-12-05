import { getCameraPreset, type CameraPresetId } from "./presets";
import type { CameraPose } from "./director";
import type { Vector3 } from "../navigation/types";

export type OcclusionHit = {
  blocked: boolean;
  blockerId?: string;
};

export interface OcclusionRaycaster {
  trace(from: Vector3, to: Vector3): OcclusionHit;
}

export type CameraOcclusionResolution = {
  position: Vector3;
  blocked: boolean;
  blockerId?: string;
  distanceScale: number;
};

function lerp(a: Vector3, b: Vector3, alpha: number): Vector3 {
  return [
    a[0] + (b[0] - a[0]) * alpha,
    a[1] + (b[1] - a[1]) * alpha,
    a[2] + (b[2] - a[2]) * alpha,
  ];
}

export function resolveOccludedCameraPose(
  pose: CameraPose,
  presetId: CameraPresetId,
  raycaster: OcclusionRaycaster,
  candidateScales: readonly number[] = [1, 0.9, 0.8, 0.7, 0.6, 0.5]
): CameraOcclusionResolution {
  const preset = getCameraPreset(presetId);
  const minScale = preset.minDistance / preset.maxDistance;
  let lastHit: OcclusionHit = { blocked: false };

  for (const candidateScale of candidateScales) {
    const clampedScale = Math.max(minScale, Math.min(1, candidateScale));
    const candidatePosition = lerp(pose.target, pose.position, clampedScale);
    const hit = raycaster.trace(candidatePosition, pose.target);
    if (!hit.blocked) {
      return {
        position: candidatePosition,
        blocked: false,
        distanceScale: clampedScale,
      };
    }
    lastHit = hit;
  }

  return {
    position: lerp(pose.target, pose.position, minScale),
    blocked: true,
    blockerId: lastHit.blockerId,
    distanceScale: minScale,
  };
}
