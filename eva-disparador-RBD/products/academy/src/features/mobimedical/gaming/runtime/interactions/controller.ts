import { InteractionQueue } from "./queue";
import { InteractionRegistry } from "./registry";
import type {
  InteractionAvailability,
  InteractionExecutionContext,
  InteractionRequest,
} from "./types";

type ControllerClock = () => number;

function defaultClock() {
  return Date.now();
}

export type InteractionControllerSnapshot = {
  completedInteractionIds: ReadonlySet<string>;
  cooldownByInteractionId: ReadonlyMap<string, number>;
};

export class InteractionController {
  private readonly registry: InteractionRegistry;
  private readonly queue: InteractionQueue;
  private readonly now: ControllerClock;
  private readonly completedInteractionIds = new Set<string>();
  private readonly cooldownByInteractionId = new Map<string, number>();

  constructor(options: {
    registry: InteractionRegistry;
    queue?: InteractionQueue;
    now?: ControllerClock;
  }) {
    this.registry = options.registry;
    this.queue = options.queue ?? new InteractionQueue(options.now);
    this.now = options.now ?? defaultClock;
  }

  private createContext(): InteractionExecutionContext {
    return {
      completedInteractionIds: this.completedInteractionIds,
      cooldownByInteractionId: this.cooldownByInteractionId,
      nowMs: this.now(),
    };
  }

  request(request: InteractionRequest) {
    const availability = this.registry.evaluate(request, this.createContext());
    if (!availability.available) {
      return { accepted: false as const, reason: availability.reason };
    }

    const entry = this.queue.enqueue(request, availability.definition.priority ?? 0);
    return { accepted: true as const, entry };
  }

  claimNext() {
    return this.queue.claimNext((entry) => this.registry.evaluate(entry, this.createContext()).available);
  }

  settle(queueId: string, outcome: "completed" | "failed" | "cancelled") {
    const entry = this.queue.settle(queueId, outcome);
    if (!entry) return undefined;

    if (outcome === "completed") {
      this.completedInteractionIds.add(entry.interactionId);
      const definition = this.registry.get(entry.interactionId);
      if (definition?.cooldownMs) {
        this.cooldownByInteractionId.set(definition.id, this.now() + definition.cooldownMs);
      }
    }

    return entry;
  }

  evaluate(request: InteractionRequest): InteractionAvailability {
    return this.registry.evaluate(request, this.createContext());
  }

  snapshot(): InteractionControllerSnapshot {
    return {
      completedInteractionIds: new Set(this.completedInteractionIds),
      cooldownByInteractionId: new Map(this.cooldownByInteractionId),
    };
  }

  getQueue() {
    return this.queue;
  }
}
