import { serve } from "https://deno.land/std@0.168.0/http/server.ts";
import {
  createServiceClient,
  errorResponse,
  handlePreflight,
  jsonResponse,
  logEvent,
  requireInternalRequest,
} from "../_shared/request-security.ts";

const BATCH_LIMIT = 20;

serve(async (request) => {
  const preflight = handlePreflight(request);
  if (preflight) return preflight;
  if (request.method !== "POST") {
    return jsonResponse(request, 405, {
      error: { code: "method_not_allowed" },
    });
  }

  try {
    await requireInternalRequest(request);
    if (request.headers.get("x-eva-warmup-enabled") !== "true") {
      return jsonResponse(request, 200, {
        ok: true,
        status: "disabled",
        promoted: 0,
        simulated: 0,
      });
    }

    const client = createServiceClient();
    const { data: promoted, error: promotionError } = await client.rpc(
      "promote_ready_warmup_contacts",
      { p_limit: BATCH_LIMIT },
    );
    if (promotionError) throw promotionError;

    let simulated = 0;
    for (let index = 0; index < BATCH_LIMIT; index += 1) {
      const workerId = crypto.randomUUID();
      const { data: claimed, error: claimError } = await client.rpc("claim_warmup_contacts", {
        p_limit: 1,
        p_worker_id: workerId,
      });
      if (claimError) throw claimError;
      const contact = claimed?.[0] as { id?: string } | undefined;
      if (!contact?.id) break;

      const { error: completeError } = await client.rpc("complete_warmup_simulation", {
        p_contact_id: contact.id,
        p_worker_id: workerId,
      });
      if (completeError) throw completeError;
      simulated += 1;
    }

    logEvent("warmup_simulation_completed", {
      promoted: promoted ?? 0,
      simulated,
    });
    return jsonResponse(request, 200, {
      ok: true,
      status: "simulated",
      promoted: promoted ?? 0,
      simulated,
    });
  } catch (error) {
    logEvent("warmup_simulation_failed", {
      error_type: error instanceof Error ? error.name : typeof error,
    });
    return errorResponse(request, error);
  }
});
