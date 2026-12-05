import type { Vector3 } from "../navigation/types";

export type CameraPresetId =
  | "follow"
  | "conversation"
  | "overview"
  | "explorationDesktop"
  | "explorationMobile"
  | "approachTarget"
  | "dialogueTwoShot"
  | "dialogueSellerShoulder"
  | "dialogueNpcShoulder"
  | "clueInspection"
  | "reactionCloseup";

export type CameraPreset = {
  id: CameraPresetId;
  distance: number;
  height: number;
  sideOffset: number;
  lookAhead: number;
  damping: number;
  minDistance: number;
  maxDistance: number;
  focusOffset: Vector3;
};

export const cameraPresets: Record<CameraPresetId, CameraPreset> = {
  follow: {
    id: "follow",
    distance: 2.8,
    height: 2,
    sideOffset: 0.4,
    lookAhead: 0.75,
    damping: 0.16,
    minDistance: 1.25,
    maxDistance: 3.2,
    focusOffset: [0, 1.35, 0],
  },
  conversation: {
    id: "conversation",
    distance: 1.8,
    height: 1.7,
    sideOffset: 0.25,
    lookAhead: 0.2,
    damping: 0.12,
    minDistance: 1,
    maxDistance: 2.2,
    focusOffset: [0, 1.45, 0],
  },
  overview: {
    id: "overview",
    distance: 5.2,
    height: 4.6,
    sideOffset: 0,
    lookAhead: 0,
    damping: 0.22,
    minDistance: 3.4,
    maxDistance: 6,
    focusOffset: [0, 0.8, 0],
  },
  explorationDesktop: {
    id: "explorationDesktop", distance: 3.2, height: 2.25, sideOffset: 0.45,
    lookAhead: 0.8, damping: 0.16, minDistance: 1.4, maxDistance: 3.5, focusOffset: [0, 1.35, 0],
  },
  explorationMobile: {
    id: "explorationMobile", distance: 2.5, height: 2.45, sideOffset: 0.2,
    lookAhead: 0.55, damping: 0.2, minDistance: 1.25, maxDistance: 2.9, focusOffset: [0, 1.25, 0],
  },
  approachTarget: {
    id: "approachTarget", distance: 2.2, height: 1.85, sideOffset: 0.3,
    lookAhead: 0.25, damping: 0.12, minDistance: 1.1, maxDistance: 2.5, focusOffset: [0, 1.35, 0],
  },
  dialogueTwoShot: {
    id: "dialogueTwoShot", distance: 2.25, height: 1.72, sideOffset: 0,
    lookAhead: 0, damping: 0.1, minDistance: 1.3, maxDistance: 2.6, focusOffset: [0, 1.42, 0],
  },
  dialogueSellerShoulder: {
    id: "dialogueSellerShoulder", distance: 1.65, height: 1.68, sideOffset: 0.48,
    lookAhead: 0.15, damping: 0.09, minDistance: 1, maxDistance: 2, focusOffset: [0, 1.48, 0],
  },
  dialogueNpcShoulder: {
    id: "dialogueNpcShoulder", distance: 1.65, height: 1.68, sideOffset: -0.48,
    lookAhead: 0.15, damping: 0.09, minDistance: 1, maxDistance: 2, focusOffset: [0, 1.48, 0],
  },
  clueInspection: {
    id: "clueInspection", distance: 1.35, height: 1.55, sideOffset: 0.25,
    lookAhead: 0, damping: 0.1, minDistance: 0.8, maxDistance: 1.7, focusOffset: [0, 1.1, 0],
  },
  reactionCloseup: {
    id: "reactionCloseup", distance: 1.15, height: 1.62, sideOffset: 0.2,
    lookAhead: 0, damping: 0.08, minDistance: 0.8, maxDistance: 1.4, focusOffset: [0, 1.5, 0],
  },
};

export function getCameraPreset(presetId: CameraPresetId) {
  return cameraPresets[presetId];
}
