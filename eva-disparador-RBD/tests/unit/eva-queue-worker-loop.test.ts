import { describe, expect, it, vi } from "vitest";
import { nextIdleDelayMs, runEvaWorkerLoop } from "../../workers/eva-queue/src/worker-loop";
import type { ClaimedEvaJob, EvaJobOutcome } from "../../workers/eva-queue/src/types";

const job = (msg_id: number, read_ct = 1): ClaimedEvaJob => ({
  msg_id,
  read_ct,
  enqueued_at: "2026-11-04T00:00:00Z",
  vt: "2026-11-04T00:02:00Z",
  message: {
    v: 1,
    job_type: "blast_contact",
    empresa_id: "e",
    aggregate_id: "a",
    correlation_id: "c",
    created_at: "2026-11-04T00:00:00Z",
  },
});

function harness(over: {
  reads: ClaimedEvaJob[][];
  handler?: (j: ClaimedEvaJob) => Promise<EvaJobOutcome>;
  maxReadCount?: number;
  pollIdleMs?: number;
  pollIdleMaxMs?: number;
  concurrency?: number;
  readBatchSize?: number;
}) {
  const controller = new AbortController();
  const queue = [...over.reads];
  const sleeps: number[] = [];
  const readQty: number[] = [];
  const ack = vi.fn(async () => {});
  const retry = vi.fn(async () => {});
  const deadLetter = vi.fn(async () => {});
  const errors: unknown[] = [];
  const run = runEvaWorkerLoop({
    queueName: "eva_inbound",
    readBatchSize: over.readBatchSize ?? 25,
    visibilityTimeoutSeconds: 120,
    concurrency: over.concurrency ?? 5,
    pollIdleMs: over.pollIdleMs ?? 1_000,
    pollIdleMaxMs: over.pollIdleMaxMs,
    maxReadCount: over.maxReadCount,
    signal: controller.signal,
    read: async (_q, _vt, qty) => {
      readQty.push(qty);
      if (!queue.length) {
        controller.abort();
        return [];
      }
      return queue.shift()!;
    },
    ack,
    retry,
    deadLetter,
    handler: over.handler ?? (async () => ({ kind: "ack" })),
    onError: (e) => errors.push(e),
    sleepFn: async (ms) => {
      sleeps.push(ms);
    },
  });
  return { run, sleeps, readQty, ack, retry, deadLetter, errors };
}

describe("eva-queue worker loop", () => {
  it("reads no more than it processes concurrently (no VT tail redelivery)", async () => {
    const h = harness({ reads: [[job(1)]], readBatchSize: 25, concurrency: 5 });
    await h.run;
    expect(h.readQty[0]).toBe(5);
    const h2 = harness({ reads: [], readBatchSize: 3, concurrency: 5 });
    await h2.run;
    expect(h2.readQty[0]).toBe(3);
  });

  it("acks only after handler success", async () => {
    const h = harness({
      reads: [[job(1), job(2)]],
      handler: async (j) => {
        if (j.msg_id === 2) throw new Error("boom");
        return { kind: "ack" };
      },
    });
    await h.run;
    expect(h.ack).toHaveBeenCalledTimes(1);
    expect(h.ack).toHaveBeenCalledWith("eva_inbound", [1]);
    expect(h.deadLetter).not.toHaveBeenCalled();
  });

  it("dead-letters a job that keeps throwing once read_ct reaches the limit", async () => {
    const h = harness({
      reads: [[job(1, 4), job(2, 5), job(3, 9)]],
      maxReadCount: 5,
      handler: async () => {
        throw new Error("poison");
      },
    });
    await h.run;
    expect(h.deadLetter).toHaveBeenCalledTimes(2);
    expect(h.deadLetter.mock.calls.map((c) => (c as unknown[])[1])).toEqual([
      expect.objectContaining({ msg_id: 2 }),
      expect.objectContaining({ msg_id: 3 }),
    ]);
    expect(h.deadLetter.mock.calls[0]?.[2]).toBe("max_read_count_exceeded");
    expect(h.ack).not.toHaveBeenCalled();
  });

  it("defaults the limit to 5 and survives a failing DLQ call", async () => {
    const h = harness({
      reads: [[job(1, 5)]],
      handler: async () => {
        throw new Error("poison");
      },
    });
    h.deadLetter.mockRejectedValueOnce(new Error("dlq down"));
    await h.run;
    expect(h.deadLetter).toHaveBeenCalledTimes(1);
    expect(h.errors).toHaveLength(2);
  });

  it("does not cap explicit retry outcomes (flag-off waits)", async () => {
    const h = harness({
      reads: [[job(1, 50)]],
      handler: async () => ({ kind: "retry", delaySeconds: 60, safeError: "x" }),
    });
    await h.run;
    expect(h.retry).toHaveBeenCalledWith("eva_inbound", 1, 60);
    expect(h.deadLetter).not.toHaveBeenCalled();
  });

  it("backs off exponentially on empty polls up to the ceiling and resets on work", async () => {
    const h = harness({
      reads: [[], [], [], [], [], [job(1)], [], []],
      pollIdleMs: 1_000,
      pollIdleMaxMs: 4_000,
    });
    await h.run;
    expect(h.sleeps).toEqual([1_000, 2_000, 4_000, 4_000, 4_000, 1_000, 2_000, 4_000]);
  });

  it("nextIdleDelayMs caps and never goes below base", () => {
    expect(nextIdleDelayMs(1_000, 30_000, 1)).toBe(1_000);
    expect(nextIdleDelayMs(1_000, 30_000, 6)).toBe(30_000);
    expect(nextIdleDelayMs(1_000, 30_000, 1_000)).toBe(30_000);
    expect(nextIdleDelayMs(5_000, 1_000, 3)).toBe(5_000);
  });
});
