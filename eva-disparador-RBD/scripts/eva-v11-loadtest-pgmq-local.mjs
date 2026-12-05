const environment = process.env.EVA_ENVIRONMENT;
if (environment !== "local") {
  throw new Error("Refusing PGMQ load test: EVA_ENVIRONMENT must equal 'local'.");
}
if (process.env.EVA_LOADTEST_CONFIRM !== "FAKE_PROVIDER_ONLY") {
  throw new Error("Refusing PGMQ load test: set EVA_LOADTEST_CONFIRM=FAKE_PROVIDER_ONLY.");
}

const url = process.env.SUPABASE_URL?.replace(/\/+$/, "");
const key = process.env.SUPABASE_SERVICE_ROLE_KEY;
if (!url || !key) throw new Error("SUPABASE_URL and SUPABASE_SERVICE_ROLE_KEY are required.");

const total = Math.max(1, Number(process.env.EVA_LOADTEST_TOTAL || 250000));
const batchSize = Math.min(500, Math.max(1, Number(process.env.EVA_LOADTEST_BATCH || 500)));
const readSize = Math.min(500, Math.max(1, Number(process.env.EVA_LOADTEST_READ || 500)));
const queueName = "eva_reconcile";
const correlationPrefix = `loadtest-${Date.now()}`;

async function rpc(name, body) {
  const response = await fetch(`${url}/rest/v1/rpc/${name}`, {
    method: "POST",
    headers: {
      "Content-Type": "application/json",
      Authorization: `Bearer ${key}`,
      apikey: key,
    },
    body: JSON.stringify(body),
  });
  const text = await response.text();
  if (!response.ok) throw new Error(`${name}:${response.status}:${text.slice(0, 300)}`);
  return text ? JSON.parse(text) : null;
}

const enqueueStarted = performance.now();
for (let offset = 0; offset < total; offset += batchSize) {
  const size = Math.min(batchSize, total - offset);
  const messages = Array.from({ length: size }, (_, index) => {
    const sequence = offset + index + 1;
    return {
      v: 1,
      job_type: "reconcile_delivery",
      empresa_id: "00000000-0000-0000-0000-000000000001",
      aggregate_id: `synthetic-${sequence}`,
      correlation_id: `${correlationPrefix}-${sequence}`,
      created_at: new Date().toISOString(),
    };
  });
  await rpc("eva_queue_send_batch", {
    p_queue_name: queueName,
    p_messages: messages,
    p_delay: 0,
  });
}
const enqueueMs = performance.now() - enqueueStarted;

let acknowledged = 0;
const drainStarted = performance.now();
while (acknowledged < total) {
  const rows = await rpc("eva_queue_read", {
    p_queue_name: queueName,
    p_vt: 300,
    p_qty: Math.min(readSize, total - acknowledged),
  });
  if (!Array.isArray(rows) || rows.length === 0) {
    throw new Error(`queue_drain_stalled:${acknowledged}/${total}`);
  }
  const foreign = rows.filter(
    (row) => !String(row?.message?.correlation_id || "").startsWith(correlationPrefix),
  );
  if (foreign.length) {
    throw new Error("Local load-test queue contained non-load-test jobs; aborting without ACK.");
  }
  await rpc("eva_queue_ack", {
    p_queue_name: queueName,
    p_message_ids: rows.map((row) => row.msg_id),
  });
  acknowledged += rows.length;
}
const drainMs = performance.now() - drainStarted;

console.log(
  JSON.stringify({
    total,
    batchSize,
    readSize,
    enqueueMs: Math.round(enqueueMs),
    enqueueJobsPerSecond: Number((total / (enqueueMs / 1000)).toFixed(2)),
    drainMs: Math.round(drainMs),
    drainJobsPerSecond: Number((total / (drainMs / 1000)).toFixed(2)),
    acknowledged,
    provider: "FAKE/NO_EXTERNAL_EFFECT",
    environment,
  }),
);
