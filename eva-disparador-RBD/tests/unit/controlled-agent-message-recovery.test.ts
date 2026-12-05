import { describe, expect, it } from "vitest";
import { readFile } from "node:fs/promises";
import { resolve } from "node:path";

const read = (path: string) => readFile(resolve(process.cwd(), path), "utf8");

describe("controlled agent-message recovery", () => {
  it("claims only a requested UUID through the canonical worker", async () => {
    const worker = await read("supabase/functions/process-message-worker/index.ts");
    expect(worker).toContain("function readRequestedJobId");
    expect(worker).toContain('throw new HttpError(400, "invalid_job_id"');
    expect(worker).toContain('supabase.rpc("claim_agent_message_job"');
    expect(worker).toContain("p_job_id: requestedJobId");
    expect(worker).toContain("const limit = requestedJobId\n      ? 1");
  });

  it("rechecks every reply gate and limits execution to service_role", async () => {
    const migration = await read(
      "supabase/migrations/20260909200108_claim_specific_agent_message_job.sql",
    );
    expect(migration).toContain("WHERE job.id = p_job_id");
    expect(migration).toContain("conversation.agent_paused = false");
    expect(migration).toContain("eva_external_effect_allowed_internal('whatsapp_agent_reply'");
    expect(migration).toContain("scope.used_attempts < scope.max_attempts");
    expect(migration).toContain("REVOKE ALL ON FUNCTION public.claim_agent_message_job");
    expect(migration).toContain("TO service_role");
  });

  it("holds an OpenAI 429 instead of retrying the same conversation in a tight loop", async () => {
    const processMessage = await read("supabase/functions/process-message/index.ts");
    const worker = await read("supabase/functions/process-message-worker/index.ts");
    const failure = await read("supabase/functions/_shared/inbound-worker-utils.ts");
    expect(processMessage).toContain("class OpenAiRateLimitError");
    expect(processMessage).toContain("async function readSafeOpenAiError");
    expect(processMessage).toContain("provider_code: providerError.code");
    expect(processMessage).toContain('error.providerCode === "insufficient_quota"');
    expect(processMessage).toContain(
      'error_code: quotaExhausted ? "openai_quota_exhausted" : "openai_rate_limited"',
    );
    expect(worker).toContain(
      "computeAgentMessageRetryDelayMsForError(errorCategory, job.attempt_count)",
    );
    expect(failure).toContain("OPENAI_QUOTA_RETRY_DELAY_MS = 4 * 60 * 60 * 1_000");
    expect(failure).toContain('case "process_message_openai_rate_limited"');
    expect(failure).toContain('case "process_message_openai_quota_exhausted"');
  });
});
