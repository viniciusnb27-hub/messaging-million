import { describe, expect, it } from "vitest";
import { InteractionQueue } from "./queue";

describe("InteractionQueue", () => {
  it("claims pending interactions by priority and FIFO order", () => {
    let now = 1000;
    const queue = new InteractionQueue(() => now);

    queue.enqueue({ interactionId: "small-talk", actorId: "consultant" }, 1);
    now += 10;
    queue.enqueue({ interactionId: "pitch", actorId: "consultant" }, 5);
    now += 10;
    queue.enqueue({ interactionId: "follow-up", actorId: "consultant" }, 5);

    expect(queue.claimNext()?.interactionId).toBe("pitch");
    expect(queue.claimNext()?.interactionId).toBe("follow-up");
    expect(queue.claimNext()?.interactionId).toBe("small-talk");
  });

  it("filters pending items and preserves settled entries until cleanup", () => {
    const queue = new InteractionQueue(() => 500);
    const first = queue.enqueue({ interactionId: "talk", actorId: "consultant", targetId: "marina" }, 1);
    const second = queue.enqueue({ interactionId: "inspect", actorId: "consultant", targetId: "door" }, 2);

    expect(queue.peekPending((entry) => entry.targetId === "marina")?.queueId).toBe(first.queueId);

    queue.settle(second.queueId, "cancelled");
    queue.settle(first.queueId, "completed");
    expect(queue.size()).toBe(2);

    queue.clearCompleted();
    expect(queue.size()).toBe(0);
  });
});
