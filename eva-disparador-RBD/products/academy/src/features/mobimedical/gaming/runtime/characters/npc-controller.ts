import { NavigationService } from "../navigation/navigation-service";
import type { NavigationPath, Vector3 } from "../navigation/types";
import { AnimationController, type AnimationCue } from "./animation-controller";
import { CharacterAgent } from "./character-agent";
import type { CharacterSnapshot, CharacterSpeechMode } from "./types";

function distanceBetween(a: Vector3, b: Vector3) {
  return Math.hypot(a[0] - b[0], a[1] - b[1], a[2] - b[2]);
}

export type NpcUpdate<TClip = string> = {
  snapshot: CharacterSnapshot;
  clip: TClip | null;
  engaged: boolean;
};

export class NpcController<TClip = string> {
  private readonly agent: CharacterAgent;
  private readonly animationController?: AnimationController<TClip>;
  private readonly navigation?: NavigationService;
  private speechMode: CharacterSpeechMode = "silent";
  private pendingReaction: AnimationCue["reaction"] = null;
  private focusTarget?: Vector3;

  constructor(options: {
    agent: CharacterAgent;
    animationController?: AnimationController<TClip>;
    navigation?: NavigationService;
  }) {
    this.agent = options.agent;
    this.animationController = options.animationController;
    this.navigation = options.navigation;
  }

  getSnapshot() {
    return this.agent.getSnapshot();
  }

  async navigateTo(destination: Vector3) {
    const start = this.agent.getSnapshot().position;
    const path = this.navigation
      ? await this.navigation.planPath({ start, goal: destination })
      : ({
          points: [start, destination],
          distance: distanceBetween(start, destination),
          strategy: "direct",
          reachable: true,
        } satisfies NavigationPath);
    this.agent.assignPath(path);
    return path;
  }

  focus(target?: Vector3) {
    this.focusTarget = target;
    if (target) this.agent.lookAt(target);
  }

  speak(mode: CharacterSpeechMode) {
    this.speechMode = mode;
  }

  react(reaction: "positive" | "concerned") {
    this.pendingReaction = reaction;
  }

  stop() {
    this.agent.stop();
    this.speechMode = "silent";
    this.pendingReaction = null;
  }

  step(deltaSeconds: number): NpcUpdate<TClip> {
    const snapshot = this.agent.step(deltaSeconds);
    if (this.focusTarget && !snapshot.moving) {
      this.agent.lookAt(this.focusTarget);
    }

    const cue: AnimationCue = {
      speechMode: this.speechMode,
      reaction: this.pendingReaction,
    };
    const latestSnapshot = this.agent.getSnapshot();
    const clip = this.animationController?.resolve(latestSnapshot, cue) ?? null;
    const engaged = this.focusTarget
      ? distanceBetween(latestSnapshot.position, this.focusTarget) <= latestSnapshot.interactionRadius
      : false;

    if (this.pendingReaction) {
      this.pendingReaction = null;
    }

    return {
      snapshot: latestSnapshot,
      clip,
      engaged,
    };
  }
}
