import { createClient } from "@supabase/supabase-js";
import { createWorkerSentry } from "./sentry";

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

function required(name: string) {
  const value = process.env[name]?.trim();
  if (!value) throw new Error(`missing_env:${name}`);
  return value;
}

const supabaseUrl = required("SUPABASE_URL");
const serviceRoleKey = required("SUPABASE_SERVICE_ROLE_KEY");
const pollMs = Math.min(
  60_000,
  Math.max(500, Number(process.env.EVA_QUEUE_PLANNER_POLL_MS ?? 2_000)),
);
const campaignLimit = Math.min(
  500,
  Math.max(1, Number(process.env.EVA_QUEUE_PLANNER_CAMPAIGN_LIMIT ?? 100)),
);
const sentry = createWorkerSentry({
  supabaseUrl,
  serviceRoleKey,
  releaseSha: process.env.EVA_RELEASE_SHA?.trim() || "unknown",
});
const controller = new AbortController();
const db = createClient(supabaseUrl, serviceRoleKey, {
  auth: { persistSession: false, autoRefreshToken: false },
});

for (const signal of ["SIGINT", "SIGTERM"] as const) {
  process.on(signal, () => controller.abort());
}

console.log(
  JSON.stringify({
    event: "eva_queue_planner_started",
    outboundMessagesEnabled: process.env.OUTBOUND_MESSAGES_ENABLED === "true",
    pollMs,
    campaignLimit,
  }),
);

while (!controller.signal.aborted) {
  if (process.env.OUTBOUND_MESSAGES_ENABLED !== "true") {
    await sleep(Math.max(pollMs, 5_000), controller.signal);
    continue;
  }

  try {
    // Regras e sequência de lotes ANTES de planejar: lote fora da janela, sem chip do DDD ou acima da
    // fatia pausa antes de enfileirar. O banco só age em série em andamento e com a flag ligada.
    const lotes = await db.rpc("eva_campanhas_lotes_advance" as never, {} as never);
    if (lotes.error) {
      console.error(
        JSON.stringify({
          event: "eva_queue_planner_lotes_advance_error",
          error: lotes.error.message ?? "unknown_error",
        }),
      );
      void sentry?.captureException(lotes.error, { tags: { step: "lotes_advance" } });
    } else {
      const advanced = lotes.data as unknown as { started?: number } | null;
      if ((advanced?.started ?? 0) > 0)
        console.log(JSON.stringify({ event: "eva_queue_planner_lote_started", ...advanced }));
    }
    const { data, error } = await db.rpc(
      "eva_queue_plan_running_blasts" as never,
      {
        p_campaign_limit: campaignLimit,
      } as never,
    );
    if (error) throw error;
    const result = data as unknown as { contactsQueued?: number } | null;
    if ((result?.contactsQueued ?? 0) > 0) {
      console.log(JSON.stringify({ event: "eva_queue_planner_enqueued", ...result }));
    }
  } catch (error) {
    console.error(
      JSON.stringify({
        event: "eva_queue_planner_error",
        error: error instanceof Error ? error.message : "unknown_error",
      }),
    );
  }

  await sleep(pollMs, controller.signal);
}

console.log(JSON.stringify({ event: "eva_queue_planner_stopped" }));
