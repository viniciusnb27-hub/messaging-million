import type { InteractionRequest, QueuedInteraction, QueuedInteractionStatus } from "./types";

type QueueClock = () => number;

function defaultClock() {
  return Date.now();
}

export class InteractionQueue {
  private readonly now: QueueClock;
  private readonly entries = new Map<string, QueuedInteraction>();
  private sequence = 0;

  constructor(now: QueueClock = defaultClock) {
    this.now = now;
  }

  enqueue(request: InteractionRequest, priority = 0) {
    this.sequence += 1;
    const entry: QueuedInteraction = {
      ...request,
      queueId: `${request.interactionId}:${this.sequence}`,
      priority,
      sequence: this.sequence,
      enqueuedAt: request.enqueuedAt ?? this.now(),
      status: "pending",
    };
    this.entries.set(entry.queueId, entry);
    return entry;
  }

  get(queueId: string) {
    return this.entries.get(queueId);
  }

  list(status?: QueuedInteractionStatus) {
    const entries = Array.from(this.entries.values());
    if (!status) return this.sort(entries);
    return this.sort(entries.filter((entry) => entry.status === status));
  }

  size(status?: QueuedInteractionStatus) {
    return this.list(status).length;
  }

  peekPending(filter?: (entry: QueuedInteraction) => boolean) {
    return this.list("pending").find((entry) => filter?.(entry) ?? true);
  }

  claimNext(filter?: (entry: QueuedInteraction) => boolean) {
    const entry = this.peekPending(filter);
    if (!entry) return undefined;
    entry.status = "claimed";
    entry.claimedAt = this.now();
    return entry;
  }

  settle(queueId: string, status: Exclude<QueuedInteractionStatus, "pending">) {
    const entry = this.entries.get(queueId);
    if (!entry) return undefined;
    entry.status = status;
    return entry;
  }

  clearCompleted() {
    for (const [queueId, entry] of this.entries) {
      if (entry.status === "completed" || entry.status === "failed" || entry.status === "cancelled") {
        this.entries.delete(queueId);
      }
    }
  }

  private sort(entries: readonly QueuedInteraction[]) {
    return [...entries].sort((left, right) => {
      if (right.priority !== left.priority) return right.priority - left.priority;
      if (left.enqueuedAt !== right.enqueuedAt) return left.enqueuedAt - right.enqueuedAt;
      return left.sequence - right.sequence;
    });
  }
}
