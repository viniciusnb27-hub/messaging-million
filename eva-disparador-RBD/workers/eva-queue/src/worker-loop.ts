import type { ClaimedEvaJob, EvaJobHandler } from "./types";

const sleep = (ms: number, signal: AbortSignal) =>
  new Promise<void>((resolve) => {
    if (signal.aborted) return resolve();
    const timer = setTimeout(resolve, ms);
    signal.addEventListener(
      "abort",
      () => {
        clearTimeout(timer);
        resolve();
      },
      { once: true },
    );
  });

/** Idle delay after `emptyPolls` consecutive empty/failed reads: base, 2x base, 4x base... capped at max. */
export function nextIdleDelayMs(baseMs: number, maxMs: number, emptyPolls: number) {
  const cap = Math.max(baseMs, maxMs);
  const exponent = Math.min(Math.max(emptyPolls - 1, 0), 30);
  return Math.min(cap, baseMs * 2 ** exponent);
}

export const DEFAULT_MAX_READ_COUNT = 5;

export async function runEvaWorkerLoop(input: {
  queueName: string;
  readBatchSize: number;
  visibilityTimeoutSeconds: number;
  concurrency: number;
  pollIdleMs: number;
  /** Idle backoff ceiling. Defaults to `pollIdleMs` (no backoff). */
  pollIdleMaxMs?: number;
  /**
   * Safety net for unclassified exceptions: a job whose handler throws and has already been read this many
   * times goes to the DLQ instead of reappearing forever. Explicit `retry` outcomes are not capped here
   * (handlers own that policy; e.g. flag-off waits legitimately retry many times).
   */
  maxReadCount?: number;
  signal: AbortSignal;
  read: (queueName: string, vt: number, qty: number) => Promise<ClaimedEvaJob[]>;
  ack: (queueName: string, messageIds: number[]) => Promise<void>;
  retry: (queueName: string, messageId: number, delaySeconds: number) => Promise<void>;
  deadLetter: (queueName: string, job: ClaimedEvaJob, safeError: string) => Promise<void>;
  handler: EvaJobHandler;
  onError?: (error: unknown) => void;
  sleepFn?: (ms: number, signal: AbortSignal) => Promise<void>;
}) {
  const wait = input.sleepFn ?? sleep;
  const maxReadCount = input.maxReadCount ?? DEFAULT_MAX_READ_COUNT;
  const idleMaxMs = input.pollIdleMaxMs ?? input.pollIdleMs;
  // Read only what runs concurrently right now. Every message read starts its visibility timeout at read
  // time, so reading more than we process in parallel lets the tail expire and be redelivered (duplicates).
  const readQty = Math.max(1, Math.min(input.readBatchSize, input.concurrency));
  let emptyPolls = 0;

  while (!input.signal.aborted) {
    let jobs: ClaimedEvaJob[] = [];
    try {
      jobs = await input.read(input.queueName, input.visibilityTimeoutSeconds, readQty);
    } catch (error) {
      input.onError?.(error);
      emptyPolls += 1;
      await wait(nextIdleDelayMs(input.pollIdleMs, idleMaxMs, emptyPolls), input.signal);
      continue;
    }

    if (!jobs.length) {
      emptyPolls += 1;
      await wait(nextIdleDelayMs(input.pollIdleMs, idleMaxMs, emptyPolls), input.signal);
      continue;
    }
    emptyPolls = 0;

    await Promise.all(
      jobs.map(async (job) => {
        try {
          const outcome = await input.handler(job, input.signal);
          if (outcome.kind === "ack") {
            await input.ack(input.queueName, [job.msg_id]);
            return;
          }
          if (outcome.kind === "retry") {
            await input.retry(input.queueName, job.msg_id, outcome.delaySeconds);
            return;
          }
          await input.deadLetter(input.queueName, job, outcome.safeError);
        } catch (error) {
          input.onError?.(error);
          // Never ACK on an unclassified crash: PGMQ visibility timeout makes the job visible again.
          // Except poison jobs that keep throwing: after maxReadCount reads, move them to the DLQ.
          if (job.read_ct >= maxReadCount) {
            try {
              await input.deadLetter(input.queueName, job, "max_read_count_exceeded");
            } catch (dlqError) {
              input.onError?.(dlqError);
            }
          }
        }
      }),
    );
  }
}
