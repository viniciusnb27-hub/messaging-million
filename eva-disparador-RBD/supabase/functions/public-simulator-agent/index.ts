import {
  consumePublicSimulatorRateLimit,
  createServiceClient,
  errorResponse,
  handlePreflight,
  HttpError,
  jsonResponse,
  logEvent,
  readValidatedJson,
  z,
} from "../_shared/request-security.ts";

const requestSchema = z.object({
  token: z.string().uuid(),
});

Deno.serve(async (request) => {
  const preflight = handlePreflight(request);
  if (preflight) return preflight;

  try {
    const { token } = await readValidatedJson(request, requestSchema);
    const supabase = createServiceClient();
    const { data: share, error: shareError } = await supabase
      .from("simulator_shares")
      .select("id, agent_id")
      .eq("token", token)
      .gt("expires_at", new Date().toISOString())
      .maybeSingle();
    if (shareError) throw shareError;
    if (!share) throw new HttpError(404, "not_found", "Link expirado ou inválido.");

    await consumePublicSimulatorRateLimit(supabase, request, share.id, "agent");

    const { data: agent, error: agentError } = await supabase
      .from("agents")
      .select("id, name, type")
      .eq("id", share.agent_id)
      .maybeSingle();
    if (agentError) throw agentError;
    if (!agent) throw new HttpError(404, "not_found", "Link expirado ou inválido.");

    const { data: config, error: configError } = await supabase
      .from("agent_config")
      .select(
        "agent_persona_name, company_name, welcome_message, first_prospecting_message, qualification_questions",
      )
      .eq("agent_id", share.agent_id)
      .maybeSingle();
    if (configError) throw configError;

    return jsonResponse(request, 200, { agent, config });
  } catch (error) {
    logEvent("public_simulator_agent_failed", {
      error_type: error instanceof Error ? error.name : typeof error,
    });
    return errorResponse(request, error);
  }
});
