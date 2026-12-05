import type {
  InteractionAvailability,
  InteractionDefinition,
  InteractionExecutionContext,
  InteractionRequest,
} from "./types";

export class InteractionRegistry {
  private readonly definitions = new Map<string, InteractionDefinition>();

  register(definition: InteractionDefinition) {
    if (this.definitions.has(definition.id)) {
      throw new Error(`Duplicate interaction id: ${definition.id}`);
    }
    this.definitions.set(definition.id, definition);
    return definition;
  }

  registerMany(definitions: readonly InteractionDefinition[]) {
    definitions.forEach((definition) => this.register(definition));
    return this;
  }

  get(interactionId: string) {
    return this.definitions.get(interactionId);
  }

  list() {
    return Array.from(this.definitions.values());
  }

  evaluate(request: InteractionRequest, context: InteractionExecutionContext): InteractionAvailability {
    const definition = this.get(request.interactionId);
    if (!definition) {
      return { available: false, reason: "unknown_interaction" };
    }
    if (definition.actorId !== request.actorId) {
      return { available: false, reason: "wrong_actor", definition };
    }
    if (definition.targetId && definition.targetId !== request.targetId) {
      return { available: false, reason: "wrong_target", definition };
    }
    if (
      typeof definition.maxDistance === "number"
      && typeof request.distance === "number"
      && request.distance > definition.maxDistance
    ) {
      return { available: false, reason: "too_far", definition };
    }
    if (definition.once && context.completedInteractionIds.has(definition.id)) {
      return { available: false, reason: "already_completed", definition };
    }
    if ((context.cooldownByInteractionId.get(definition.id) ?? 0) > context.nowMs) {
      return { available: false, reason: "cooldown", definition };
    }
    if (definition.prerequisites?.some((requiredId) => !context.completedInteractionIds.has(requiredId))) {
      return { available: false, reason: "missing_prerequisite", definition };
    }
    return { available: true, definition };
  }
}
