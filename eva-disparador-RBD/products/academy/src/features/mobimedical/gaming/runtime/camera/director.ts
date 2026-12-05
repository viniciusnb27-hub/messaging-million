import { cameraPresets, type CameraPresetId } from "./presets";
import type { Vector3 } from "../navigation/types";

export type CameraPose = {
  presetId: CameraPresetId;
  position: Vector3;
  target: Vector3;
};

function add(a: Vector3, b: Vector3): Vector3 {
  return [a[0] + b[0], a[1] + b[1], a[2] + b[2]];
}

function scale(vector: Vector3, scalar: number): Vector3 {
  return [vector[0] * scalar, vector[1] * scalar, vector[2] * scalar];
}

function lerp(a: Vector3, b: Vector3, alpha: number): Vector3 {
  return [
    a[0] + (b[0] - a[0]) * alpha,
    a[1] + (b[1] - a[1]) * alpha,
    a[2] + (b[2] - a[2]) * alpha,
  ];
}

export class CameraDirector {
  compose(subject: Vector3, headingRadians: number, presetId: CameraPresetId, focusTarget?: Vector3): CameraPose {
    const preset = cameraPresets[presetId];
    const forward: Vector3 = [Math.sin(headingRadians), 0, Math.cos(headingRadians)];
    const right: Vector3 = [forward[2], 0, -forward[0]];
    const targetBase = focusTarget ? lerp(subject, focusTarget, 0.5) : subject;
    const target = add(targetBase, preset.focusOffset);
    const lookAheadOffset = scale(forward, preset.lookAhead);
    const subjectAnchor = add(subject, lookAheadOffset);
    const position = add(
      add(subjectAnchor, scale(right, preset.sideOffset)),
      [-forward[0] * preset.distance, preset.height, -forward[2] * preset.distance]
    );

    return {
      presetId,
      position,
      target,
    };
  }

  blend(current: CameraPose, desired: CameraPose, alpha: number): CameraPose {
    const clampedAlpha = Math.max(0, Math.min(1, alpha));
    return {
      presetId: desired.presetId,
      position: lerp(current.position, desired.position, clampedAlpha),
      target: lerp(current.target, desired.target, clampedAlpha),
    };
  }
}
