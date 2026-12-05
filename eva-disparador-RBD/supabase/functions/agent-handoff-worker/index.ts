import { serve } from "https://deno.land/std@0.168.0/http/server.ts";
import {
  corsHeaders as buildCorsHeaders,
  createServiceClient,
  handlePreflight,
  logEvent,
  requireInternalRequest,
} from "../_shared/request-security.ts";

const clamp = (value: unknown) => {
  const numberValue = Number(value ?? 5);
  return Number.isFinite(numberValue) ? Math.max(1, Math.min(25, Math.floor(numberValue))) : 5;
};

serve(async (req) => {
  const corsHeaders = buildCorsHeaders(req);
  const preflight = handlePreflight(req);
  if (preflight) return preflight;
  try {
    await requireInternalRequest(req);
    const body = await req.json().catch(() => ({}));
    const workerId = crypto.randomUUID();
    const supabase = createServiceClient();
    const { data: jobs, error: claimError } = await supabase.rpc("claim_agent_handoff_jobs", {
      p_limit: clamp(body.limit),
      p_worker_id: workerId,
    });
    if (claimError) throw claimError;
    let completed = 0;
    for (const job of jobs || []) {
      const { error } = await supabase.rpc("apply_agent_handoff_job", {
        p_job_id: job.id,
        p_worker_id: workerId,
      });
      if (!error) {
        completed += 1;
        continue;
      }
      await supabase
        .from("agent_handoff_jobs")
        .update({
          status: "failed",
          claimed_by: null,
          claimed_at: null,
          next_attempt_at: new Date(Date.now() + 60_000).toISOString(),
          safe_error: "pipeline_update_failed",
          updated_at: new Date().toISOString(),
        })
        .eq("id", job.id)
        .eq("claimed_by", workerId);
      logEvent("agent_handoff_pipeline_failed", {
        job_id: job.id,
        error_type: "rpc_error",
      });
    }
    return new Response(JSON.stringify({ ok: true, claimed: (jobs || []).length, completed }), {
      headers: { ...corsHeaders, "Content-Type": "application/json" },
    });
  } catch (error) {
    logEvent("agent_handoff_worker_failed", {
      error_type: error instanceof Error ? error.name : "unknown",
    });
    return new Response(JSON.stringify({ error: "handoff_worker_failed" }), {
      status: 500,
      headers: { ...corsHeaders, "Content-Type": "application/json" },
    });
  }
});
