import { serve } from "https://deno.land/std@0.168.0/http/server.ts";
import {
  createServiceClient,
  errorResponse,
  HttpError,
  jsonResponse,
  logEvent,
  requireInternalRequest,
  requirePost,
} from "../_shared/request-security.ts";

serve(async (request) => {
  try {
    requirePost(request);
    await requireInternalRequest(request);

    const service = createServiceClient();
    const { data, error } = await service.rpc("refresh_retention_candidates_for_service", {
      p_limit: 250,
      p_owner_user_id: null,
    });
    if (error) {
      logEvent("data_retention_failed", { error_code: error.code ?? "unknown" });
      throw new HttpError(500, "retention_failed", "A retenção não foi concluída.");
    }

    const candidatesQueued = typeof data === "number" ? data : 0;
    logEvent("data_retention_candidates_refreshed", { candidates_queued: candidatesQueued });
    return jsonResponse(request, 200, { ok: true, candidates_queued: candidatesQueued });
  } catch (error) {
    return errorResponse(request, error);
  }
});
