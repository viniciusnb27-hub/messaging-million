export type InteractionDefinition = {
  id: string;
  label: string;
  actorId: string;
  targetId?: string;
  maxDistance?: number;
  cooldownMs?: number;
  priority?: number;
  once?: boolean;
  prerequisites?: readonly string[];
  payload?: Readonly<Record<string, unknown>>;
};

export type InteractionRequest = {
  interactionId: string;
  actorId: string;
  targetId?: string;
  distance?: number;
  payload?: Readonly<Record<string, unknown>>;
  enqueuedAt?: number;
};

export type QueuedInteractionStatus = "pending" | "claimed" | "completed" | "failed" | "cancelled";

export type QueuedInteraction = InteractionRequest & {
  queueId: string;
  priority: number;
  sequence: number;
  enqueuedAt: number;
  claimedAt?: number;
  status: QueuedInteractionStatus;
};

export type InteractionExecutionContext = {
  completedInteractionIds: ReadonlySet<string>;
  cooldownByInteractionId: ReadonlyMap<string, number>;
  nowMs: number;
};

export type InteractionAvailability =
  | { available: true; definition: InteractionDefinition }
  | {
      available: false;
      reason:
        | "unknown_interaction"
        | "wrong_actor"
        | "wrong_target"
        | "too_far"
        | "cooldown"
        | "already_completed"
        | "missing_prerequisite";
      definition?: InteractionDefinition;
    };
