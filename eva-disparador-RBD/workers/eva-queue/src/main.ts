import { loadWorkerConfig } from "./config";
import { createEvaHandlerRegistry } from "./handlers";
import { createEvaQueueClient } from "./queue-client";
import { createWorkerSentry } from "./sentry";
import { runEvaWorkerLoop } from "./worker-loop";

const config = loadWorkerConfig();
const queue = createEvaQueueClient(config);
const sentry = createWorkerSentry(config);
const controller = new AbortController();

// Só observa quando o Sentry existe; sem ele o comportamento padrão do processo não muda.
if (sentry) {
  process.on("unhandledRejection", (reason) => {
    void sentry.captureException(reason, { tags: { queue: config.queueName, lane: config.lane } });
  });
}

for (const signal of ["SIGINT", "SIGTERM"] as const) {
  process.on(signal, () => controller.abort());
}

const handler = createEvaHandlerRegistry({
  db: queue.db,
  projectUrl: config.supabaseUrl,
  serviceRoleKey: config.serviceRoleKey,
  lane: config.lane,
  outboundMessagesEnabled: config.outboundMessagesEnabled,
  dispatchAuthority: config.dispatchAuthority,
  sendQueue: queue.send,
});

console.log(
  JSON.stringify({
    event: "eva_worker_started",
    lane: config.lane,
    queue: config.queueName,
    releaseSha: config.releaseSha,
    outboundMessagesEnabled: config.outboundMessagesEnabled,
    dispatchAuthorityEnabled: config.dispatchAuthority.enabled,
    dispatchGenerationConfigured: config.dispatchAuthority.generation !== null,
  }),
);

await runEvaWorkerLoop({
  queueName: config.queueName,
  readBatchSize: config.readBatchSize,
  visibilityTimeoutSeconds: config.visibilityTimeoutSeconds,
  concurrency: config.concurrency,
  pollIdleMs: config.pollIdleMs,
  pollIdleMaxMs: config.pollIdleMaxMs,
  maxReadCount: config.maxReadCount,
  signal: controller.signal,
  read: queue.read,
  ack: queue.ack,
  retry: queue.retry,
  deadLetter: queue.deadLetter,
  handler,
  onError: (error) => {
    void sentry?.captureException(error, { tags: { queue: config.queueName, lane: config.lane } });
    console.error(
      JSON.stringify({
        event: "eva_worker_error",
        lane: config.lane,
        error: error instanceof Error ? error.message : "unknown_error",
      }),
    );
  },
});

console.log(JSON.stringify({ event: "eva_worker_stopped", lane: config.lane }));
