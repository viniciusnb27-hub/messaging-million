import { serve } from "https://deno.land/std@0.168.0/http/server.ts";
import { createClient } from "https://esm.sh/@supabase/supabase-js@2.49.1";
import {
  corsHeaders as buildCorsHeaders,
  fetchWithTimeout,
  handlePreflight,
  logEvent,
  requireInternalRequest,
} from "../_shared/request-security.ts";
import { blastCronTriggerTimeoutMs } from "../_shared/blastBatch.ts";

serve(async (req) => {
  const corsHeaders = buildCorsHeaders(req);
  const preflight = handlePreflight(req);
  if (preflight) return preflight;

  try {
    await requireInternalRequest(req);
    const supabase = createClient(
      Deno.env.get("SUPABASE_URL")!,
      Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!,
    );
    if (Deno.env.get("OUTBOUND_MESSAGES_ENABLED") !== "true") {
      return new Response(JSON.stringify({ ok: true, skipped: "outbound_disabled" }), {
        headers: { ...corsHeaders, "Content-Type": "application/json" },
      });
    }
    const { data: lease } = await supabase.rpc("acquire_job_lease", {
      p_job_name: "blast-cron",
      p_lease_seconds: 55,
    });
    if (!lease)
      return new Response(JSON.stringify({ ok: true, skipped: "lease_held" }), {
        headers: { ...corsHeaders, "Content-Type": "application/json" },
      });

    // 1. Find scheduled campaigns that are due
    const { data: scheduled } = await supabase
      .from("blast_campaigns")
      .select("id")
      .eq("status", "pending")
      .not("scheduled_at", "is", null)
      .lte("scheduled_at", new Date().toISOString());

    // 2. Find running campaigns that still have pending contacts (auto-continuation)
    const { data: running } = await supabase
      .from("blast_campaigns")
      .select("id")
      .eq("status", "running");

    const campaignsToProcess: string[] = [];

    if (scheduled) campaignsToProcess.push(...scheduled.map((c) => c.id));

    if (running) {
      for (const camp of running) {
        const { count } = await supabase
          .from("blast_contacts")
          .select("id", { count: "exact", head: true })
          .eq("campaign_id", camp.id)
          .eq("status", "pending");
        if (count && count > 0) campaignsToProcess.push(camp.id);
      }
    }

    console.log(`Blast cron: ${campaignsToProcess.length} campaigns to process`);

    const supabaseUrl = Deno.env.get("SUPABASE_URL")!;
    // O segredo interno já foi validado acima (RPC verify_internal_request_secret_for_service);
    // o processador o revalida pelo mesmo caminho, então repassamos o que o chamador enviou.
    // Não existe env com esse segredo: ele só vive no banco. Sem credencial, falha fechado.
    const internalSecret = req.headers.get("x-eva-internal-secret")?.trim();
    const serviceRoleKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")?.trim();
    if (!internalSecret || !serviceRoleKey) {
      throw new Error("blast-cron: credencial interna indisponível para chamar o blast-processor");
    }

    // Disparos em sequência (cada chamada do processador usa até ~25 s). Para antes de estourar
    // o lease de 55 s; o que sobrar entra no próximo tique do agendador.
    const startedAt = Date.now();
    let triggered = 0;
    let failed = 0;
    const deferred: string[] = [];
    for (const campaignId of campaignsToProcess) {
      const timeoutMs = blastCronTriggerTimeoutMs(startedAt, Date.now());
      if (timeoutMs === null) {
        deferred.push(campaignId);
        continue;
      }
      try {
        const response = await fetchWithTimeout(
          `${supabaseUrl}/functions/v1/blast-processor`,
          {
            method: "POST",
            headers: {
              "Content-Type": "application/json",
              Authorization: `Bearer ${serviceRoleKey}`,
              "x-eva-internal-secret": internalSecret,
            },
            body: JSON.stringify({ campaign_id: campaignId }),
          },
          timeoutMs,
        );
        if (!response.ok) {
          failed += 1;
          const body = (await response.text().catch(() => "")).slice(0, 200);
          console.error(
            `blast-processor rejected campaign ${campaignId}: status ${response.status} ${body}`,
          );
          continue;
        }
        triggered += 1;
        console.log(`Triggered blast-processor for campaign ${campaignId}`);
      } catch (e) {
        failed += 1;
        console.error(`Failed to trigger campaign ${campaignId}:`, e);
      }
    }
    if (deferred.length > 0) {
      console.warn(
        `Blast cron: lease budget reached, ${deferred.length} campaigns deferred to next tick: ${deferred.join(",")}`,
      );
    }

    return new Response(
      JSON.stringify({
        ok: true,
        processed: campaignsToProcess.length,
        triggered,
        failed,
        deferred: deferred.length,
      }),
      {
        headers: { ...corsHeaders, "Content-Type": "application/json" },
      },
    );
  } catch (error) {
    logEvent("blast_cron_failed", {
      error_type: error instanceof Error ? error.name : typeof error,
    });
    return new Response(JSON.stringify({ error: "Não foi possível executar o job de disparos." }), {
      status: 500,
      headers: { ...corsHeaders, "Content-Type": "application/json" },
    });
  }
});
