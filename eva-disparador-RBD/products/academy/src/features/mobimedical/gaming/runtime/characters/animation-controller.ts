import type { CharacterAnimationState, CharacterSnapshot, CharacterSpeechMode } from "./types";

export type CharacterAnimationClipMap<TClip = string> = Partial<Record<CharacterAnimationState, TClip>>;

export type AnimationCue = {
  speechMode?: CharacterSpeechMode;
  reaction?: "positive" | "concerned" | null;
};

export function resolveAnimationState(snapshot: CharacterSnapshot, cue: AnimationCue = {}): CharacterAnimationState {
  if (cue.reaction === "positive") return "reactPositive";
  if (cue.reaction === "concerned") return "reactConcerned";
  if (cue.speechMode === "listening") return "listen";
  if (cue.speechMode === "explaining") return "talkExplain";
  if (cue.speechMode === "neutral") return "talkNeutral";
  if (snapshot.moving) return "walk";
  return "idle";
}

export class AnimationController<TClip = string> {
  private readonly clips: CharacterAnimationClipMap<TClip>;
  private readonly fallbackClip: TClip | null;

  constructor(clips: CharacterAnimationClipMap<TClip>, fallbackClip: TClip | null = null) {
    this.clips = clips;
    this.fallbackClip = fallbackClip;
  }

  resolve(snapshot: CharacterSnapshot, cue: AnimationCue = {}) {
    const state = resolveAnimationState(snapshot, cue);
    return this.clips[state] ?? this.fallbackClip;
  }
}
