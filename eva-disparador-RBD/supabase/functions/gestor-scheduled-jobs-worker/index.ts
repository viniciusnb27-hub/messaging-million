import { gestorServe } from "../_shared/gestor/serve.ts";
import { errorResponse, jsonResponse, requestId } from "../_shared/gestor/http.ts";
import { serviceClient } from "../_shared/gestor/supabase.ts";
import { intervalMinutes, nextRunAt } from "./schedule.ts";
import {
  ISSUE_PLAN_GATEWAY_CHARGES,
  issuePlanGatewayCharges,
  supabaseFuneralBillingDeps,
} from "../gestor-funeral-billing-worker/issue.ts";

// Próxima execução (schedule.ts): rotina diária fica no horário local da
// expressão, sem escorregar a cada execução.
function nextRun(job: { schedule_expression: string; timezone?: string | null }): string {
  return nextRunAt(job.schedule_expression, job.timezone).toISOString();
}

// A régua de cobrança roda a cada 15 minutos; os demais jobs mantêm a chave
// por hora. A chave evita duas execuções do mesmo job na mesma janela.
function runIdempotencyKey(job: {
  job_type: string;
  organization_id: string;
  schedule_expression: string;
}): string {
  const now = new Date();
  if (job.job_type === "RUN_COLLECTION_CADENCE") {
    const bucket = Math.floor(now.getTime() / (intervalMinutes(job.schedule_expression) * 60_000));
    return `${job.job_type}:${job.organization_id}:${bucket}`;
  }
  return `${job.job_type}:${job.organization_id}:${now.toISOString().slice(0, 13)}`;
}

// Jobs com comando próprio; os demais passam por run_safe_job_handler.
async function runJob(
  client: ReturnType<typeof serviceClient>,
  job: { id: string; job_type: string; organization_id: string },
): Promise<unknown> {
  if (job.job_type === "RUN_COLLECTION_CADENCE") {
    const { data, error } = await client.rpc("command_run_collection_cadence", {
      input: { organizationId: job.organization_id },
    });
    if (error) throw error;
    return data;
  }
  // Boleto/Pix da mensalidade no Asaas (frente H19): precisa da API do Asaas.
  if (job.job_type === ISSUE_PLAN_GATEWAY_CHARGES) {
    const encryptionKey = Deno.env.get("GESTOR_DATA_ENCRYPTION_KEY");
    if (!encryptionKey) throw new Error("Chave de criptografia não configurada.");
    return issuePlanGatewayCharges(
      supabaseFuneralBillingDeps(client, encryptionKey),
      job.organization_id,
    );
  }
  const { data, error } = await client.rpc("run_safe_job_handler", { target_job_id: job.id });
  if (error) throw error;
  return data;
}

gestorServe(async (request) => {
  const id = requestId(request);
  try {
    const expected = Deno.env.get("GESTOR_INTERNAL_API_HMAC_SECRET");
    if (!expected || request.headers.get("authorization") !== `Bearer ${expected}`) {
      return jsonResponse({ error: "Unauthorized" }, 401);
    }

    const client = serviceClient();
    const workerName = `jobs-${crypto.randomUUID()}`;
    const { data: jobs, error } = await client.rpc("claim_scheduled_jobs", {
      worker_name: workerName,
      batch_size: 20,
    });
    if (error) throw error;

    const results = [];
    for (const job of jobs ?? []) {
      const idempotencyKey = runIdempotencyKey(job);
      const { data: run, error: runError } = await client
        .from("job_runs")
        .upsert(
          {
            organization_id: job.organization_id,
            scheduled_job_id: job.id,
            job_type: job.job_type,
            idempotency_key: idempotencyKey,
            status: "RUNNING",
          },
          { onConflict: "idempotency_key", ignoreDuplicates: true },
        )
        .select("*")
        .maybeSingle();
      if (runError) throw runError;

      if (!run) {
        await client
          .from("scheduled_jobs")
          .update({
            locked_at: null,
            locked_by: null,
            next_run_at: nextRun(job),
          })
          .eq("id", job.id);
        results.push({ job: job.job_type, duplicate: true });
        continue;
      }

      try {
        const handlerResult = await runJob(client, job);

        await client
          .from("job_runs")
          .update({
            status: "SUCCEEDED",
            completed_at: new Date().toISOString(),
            result: handlerResult,
          })
          .eq("id", run.id);

        await client
          .from("scheduled_jobs")
          .update({
            last_run_at: new Date().toISOString(),
            next_run_at: nextRun(job),
            locked_at: null,
            locked_by: null,
          })
          .eq("id", job.id);

        results.push({ job: job.job_type, status: "SUCCEEDED" });
      } catch (jobError) {
        await client
          .from("job_runs")
          .update({
            status: "FAILED",
            completed_at: new Date().toISOString(),
            error_message: jobError instanceof Error ? jobError.message : String(jobError),
          })
          .eq("id", run.id);
        await client
          .from("scheduled_jobs")
          .update({ locked_at: null, locked_by: null })
          .eq("id", job.id);
        results.push({ job: job.job_type, status: "FAILED" });
      }
    }

    return jsonResponse({ workerName, results, requestId: id });
  } catch (error) {
    return errorResponse(error, id);
  }
});
