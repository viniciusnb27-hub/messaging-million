import type { SupabaseClient } from "@supabase/supabase-js";
import {
  buildAgentMessageJobFailure,
  computeAgentMessageRetryDelayMs,
  computeAgentMessageRetryDelayMsForError,
} from "../../../../supabase/functions/_shared/inbound-worker-utils";
import type { ClaimedEvaJob, EvaJobOutcome } from "../types";

type AgentJobRow = {
  id: string;
  status: string;
  attempt_count: number;
};

async function updateJob(db: SupabaseClient, jobId: string, patch: Record<string, unknown>) {
  const { error } = await db.from("agent_message_jobs").update(patch).eq("id", jobId);
  if (error) throw error;
}

export function createAgentMessageHandler(input: {
  db: SupabaseClient;
  projectUrl: string;
  serviceRoleKey: string;
  maxAttempts?: number;
}) {
  const maxAttempts = Math.max(1, input.maxAttempts ?? 6);

  return async function handleAgentMessage(
    queueJob: ClaimedEvaJob,
    signal: AbortSignal,
  ): Promise<EvaJobOutcome> {
    const jobId = queueJob.message.aggregate_id;
    const { data, error } = await input.db
      .from("agent_message_jobs")
      .select("id,status,attempt_count")
      .eq("id", jobId)
      .maybeSingle();

    if (error) {
      return {
        kind: "retry",
        delaySeconds: Math.ceil(computeAgentMessageRetryDelayMs(queueJob.read_ct) / 1000),
        safeError: "Não foi possível carregar o ledger do job de IA.",
      };
    }

    const job = data as AgentJobRow | null;
    if (!job) {
      return { kind: "dead_letter", safeError: "Job de IA não existe mais no ledger." };
    }
    if (job.status === "succeeded") return { kind: "ack" };

    let response: Response;
    try {
      response = await fetch(
        `${input.projectUrl.replace(/\/+$/, "")}/functions/v1/process-message`,
        {
          method: "POST",
          signal,
          headers: {
            "Content-Type": "application/json",
            Authorization: `Bearer ${input.serviceRoleKey}`,
            apikey: input.serviceRoleKey,
            "x-eva-job-id": jobId,
          },
          body: "{}",
        },
      );
    } catch {
      const failure = buildAgentMessageJobFailure("process_message_unreachable");
      const delaySeconds = Math.ceil(computeAgentMessageRetryDelayMs(queueJob.read_ct) / 1000);
      await updateJob(input.db, jobId, {
        status: "failed",
        attempt_count: Math.max(job.attempt_count, queueJob.read_ct),
        next_attempt_at: new Date(Date.now() + delaySeconds * 1000).toISOString(),
        error_category: failure.errorCategory,
        safe_error: failure.safeError,
        claimed_at: null,
        claim_token: null,
        updated_at: new Date().toISOString(),
      });
      return queueJob.read_ct >= maxAttempts
        ? { kind: "dead_letter", safeError: failure.safeError }
        : { kind: "retry", delaySeconds, safeError: failure.safeError };
    }

    let body: Record<string, unknown> | null = null;
    try {
      body = (await response.json()) as Record<string, unknown>;
    } catch {
      body = null;
    }

    if (response.ok && body?.ok === true) {
      await updateJob(input.db, jobId, {
        status: "succeeded",
        attempt_count: Math.max(job.attempt_count, queueJob.read_ct),
        next_attempt_at: null,
        error_category: null,
        safe_error: null,
        claimed_at: null,
        claim_token: null,
        updated_at: new Date().toISOString(),
      });
      return { kind: "ack" };
    }

    const remoteError =
      typeof body?.error_code === "string"
        ? `process_message_${body.error_code}`
        : response.ok
          ? "process_message_invalid_response"
          : "process_message_http_error";
    const failure = buildAgentMessageJobFailure(remoteError, response.status);
    const delaySeconds = Math.ceil(
      computeAgentMessageRetryDelayMsForError(remoteError, queueJob.read_ct) / 1000,
    );

    await updateJob(input.db, jobId, {
      status: "failed",
      attempt_count: Math.max(job.attempt_count, queueJob.read_ct),
      next_attempt_at: new Date(Date.now() + delaySeconds * 1000).toISOString(),
      error_category: failure.errorCategory,
      safe_error: failure.safeError,
      claimed_at: null,
      claim_token: null,
      updated_at: new Date().toISOString(),
    });

    const permanentHttp = [400, 401, 403, 404].includes(response.status);
    if (permanentHttp || queueJob.read_ct >= maxAttempts) {
      return { kind: "dead_letter", safeError: failure.safeError };
    }
    return { kind: "retry", delaySeconds, safeError: failure.safeError };
  };
}
