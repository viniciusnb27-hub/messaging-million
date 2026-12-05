import type { NavigationPath, Vector3 } from "../navigation/types";

export type CharacterAnimationState =
  | "idle"
  | "walk"
  | "listen"
  | "talkNeutral"
  | "talkExplain"
  | "reactPositive"
  | "reactConcerned";

export type CharacterDefinition = {
  id: string;
  label: string;
  spawn: Vector3;
  walkSpeed: number;
  interactionRadius: number;
  defaultAnimation?: CharacterAnimationState;
  availableAnimations?: readonly CharacterAnimationState[];
};

export type CharacterSnapshot = {
  id: string;
  position: Vector3;
  headingRadians: number;
  animation: CharacterAnimationState;
  moving: boolean;
  interactionRadius: number;
  target?: Vector3;
};

export type CharacterNavigationCommand = {
  destination: Vector3;
  path?: NavigationPath;
};

export type CharacterSpeechMode = "silent" | "listening" | "neutral" | "explaining";
