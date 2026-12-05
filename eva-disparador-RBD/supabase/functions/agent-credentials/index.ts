import {
  createServiceClient,
  errorResponse,
  handlePreflight,
  jsonResponse,
  logEvent,
  readValidatedJson,
  requireOwnedRecord,
  requireUser,
  z,
} from "../_shared/request-security.ts";

const schema = z.object({
  agent_id: z.string().uuid(),
  llm_api_key: z.string().trim().min(8).max(4096),
});

Deno.serve(async (request) => {
  const preflight = handlePreflight(request);
  if (preflight) return preflight;

  try {
    const user = await requireUser(request);
    const input = await readValidatedJson(request, schema);
    const supabase = createServiceClient();

    await requireOwnedRecord(supabase, "agents", input.agent_id, user.id);
    const { error } = await supabase.rpc("upsert_agent_credentials_for_service", {
      p_agent_id: input.agent_id,
      p_llm_api_key: input.llm_api_key,
    });
    if (error) throw error;

    logEvent("agent_credential_updated", { agent_id: input.agent_id, user_id: user.id });
    return jsonResponse(request, 200, { updated: true });
  } catch (error) {
    logEvent("agent_credential_update_failed", {
      error_type: error instanceof Error ? error.name : typeof error,
    });
    return errorResponse(request, error);
  }
});
