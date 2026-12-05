import { extractWithAgentLLM } from "../_shared/leadLlmExtractor.ts";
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
  history: z
    .array(
      z.object({ role: z.enum(["user", "assistant", "system"]), content: z.string().max(12_000) }),
    )
    .min(1)
    .max(50),
  required_fields: z
    .array(z.enum(["name", "cpf", "email", "birth_date"]))
    .min(1)
    .max(4),
  current_data: z.record(z.string(), z.string()).default({}),
});

Deno.serve(async (request) => {
  const preflight = handlePreflight(request);
  if (preflight) return preflight;

  try {
    const user = await requireUser(request);
    const payload = await readValidatedJson(request, schema);
    const supabase = createServiceClient();
    await requireOwnedRecord(supabase, "agents", payload.agent_id, user.id);
    const { data: agent, error } = await supabase
      .from("agents")
      .select("llm_provider, llm_model")
      .eq("id", payload.agent_id)
      .single();
    if (error || !agent) throw new Error("AGENT_NOT_FOUND");
    const { data: credential } = await supabase
      .rpc("get_agent_credentials_for_service", { p_agent_id: payload.agent_id })
      .maybeSingle();
    const agentCredential = credential as { llm_api_key?: string | null } | null;

    const captured = await extractWithAgentLLM({
      history: payload.history,
      required_fields: payload.required_fields,
      current_data: payload.current_data,
      llm_provider: agent.llm_provider,
      llm_model: agent.llm_model,
      llm_api_key: agentCredential?.llm_api_key,
    });
    return jsonResponse(request, 200, { captured });
  } catch (error) {
    logEvent("extract_lead_data_failed", {
      error_type: error instanceof Error ? error.name : typeof error,
    });
    return errorResponse(request, error);
  }
});
