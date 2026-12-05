import { serve } from "https://deno.land/std@0.168.0/http/server.ts";
import {
  HttpError,
  createServiceClient,
  errorResponse,
  handlePreflight,
  jsonResponse,
  logEvent,
  readValidatedJson,
  requirePost,
  z,
} from "../_shared/request-security.ts";
import { sha256Hex } from "../_shared/email-delivery.ts";

const inputSchema = z.object({ token: z.string().regex(/^[0-9a-f]{64}$/i) });

serve(async (request) => {
  const preflight = handlePreflight(request);
  if (preflight) return preflight;
  try {
    requirePost(request);
    const { token } = await readValidatedJson(request, inputSchema);
    const service = createServiceClient();
    const tokenHash = await sha256Hex(token);
    const { data: share, error } = await service
      .from("report_shares")
      .select("id, snapshot, expires_at")
      .eq("token_hash", tokenHash)
      .is("revoked_at", null)
      .gt("expires_at", new Date().toISOString())
      .maybeSingle();
    if (error) throw error;
    if (!share)
      throw new HttpError(404, "share_not_found", "Este compartilhamento não está disponível.");

    const { data: allowed, error: rateError } = await service.rpc(
      "consume_public_simulator_rate_limit",
      {
        p_rate_key: `report-share:${share.id}`,
        p_limit: 30,
        p_window_seconds: 60,
      },
    );
    if (rateError) throw rateError;
    if (allowed !== true) throw new HttpError(429, "rate_limited", "Tente novamente em instantes.");

    await service
      .from("report_shares")
      .update({ accessed_at: new Date().toISOString() })
      .eq("id", share.id);
    return jsonResponse(request, 200, { snapshot: share.snapshot, expires_at: share.expires_at });
  } catch (error) {
    logEvent("report_share_access_failed", {
      error_type: error instanceof Error ? error.name : typeof error,
    });
    return errorResponse(request, error);
  }
});
