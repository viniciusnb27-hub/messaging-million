import {
  consumePublicSimulatorRateLimit,
  createServiceClient,
  errorResponse,
  getAgentLlmCredential,
  handlePreflight,
  HttpError,
  jsonResponse,
  logEvent,
  readValidatedJson,
  z,
} from "../_shared/request-security.ts";
import { resolveEconomyOpenAiModel, withEconomyModelFallback } from "../_shared/openai-economy.ts";
import {
  getPlatformLlmKey,
  PLATFORM_LLM_ENDPOINT,
  PLATFORM_LLM_MODEL,
  PLATFORM_LLM_SECRET,
} from "../_shared/platformLlm.ts";

const messageSchema = z.object({
  role: z.enum(["user", "assistant"]),
  content: z.string().trim().min(1).max(6_000),
});
const requestSchema = z.object({
  token: z.string().uuid(),
  messages: z.array(messageSchema).min(1).max(24),
});

function normalizeDeepseekModel(model?: string | null): string {
  if (!model) return "deepseek-chat";
  const value = model.toLowerCase().trim();
  return value === "deepseek-reasoner" || value.includes("reason") || value === "deepseek-r1"
    ? "deepseek-reasoner"
    : "deepseek-chat";
}

async function completeChat(
  endpoint: string,
  apiKey: string,
  model: string,
  messages: Array<{ role: "system" | "user" | "assistant"; content: string }>,
): Promise<string> {
  const fetcher = endpoint.includes("api.openai.com") ? withEconomyModelFallback(fetch) : fetch;
  const response = await fetcher(endpoint, {
    method: "POST",
    headers: { Authorization: `Bearer ${apiKey}`, "Content-Type": "application/json" },
    body: JSON.stringify({ model, messages, stream: false }),
  });
  const raw = await response.text();
  if (!response.ok) {
    logEvent("public_simulator_provider_failed", { status: response.status });
    throw new HttpError(502, "provider_unavailable", "O modelo não está disponível agora.");
  }

  try {
    const payload = JSON.parse(raw) as { choices?: Array<{ message?: { content?: string } }> };
    return payload.choices?.[0]?.message?.content?.trim() ?? "";
  } catch {
    throw new HttpError(502, "provider_invalid_response", "O modelo não está disponível agora.");
  }
}

Deno.serve(async (request) => {
  const preflight = handlePreflight(request);
  if (preflight) return preflight;

  try {
    const { token, messages } = await readValidatedJson(request, requestSchema);
    const supabase = createServiceClient();
    const { data: share, error: shareError } = await supabase
      .from("simulator_shares")
      .select("id, agent_id")
      .eq("token", token)
      .gt("expires_at", new Date().toISOString())
      .maybeSingle();
    if (shareError) throw shareError;
    if (!share) throw new HttpError(404, "not_found", "Link expirado ou inválido.");

    await consumePublicSimulatorRateLimit(supabase, request, share.id, "chat");

    const { data: agent, error: agentError } = await supabase
      .from("agents")
      .select("prompt_compiled, llm_provider, llm_model")
      .eq("id", share.agent_id)
      .maybeSingle();
    if (agentError) throw agentError;
    if (!agent?.prompt_compiled)
      throw new HttpError(404, "not_found", "Link expirado ou inválido.");

    const provider = agent.llm_provider || "claude";
    const credential = await getAgentLlmCredential(supabase, share.agent_id);
    const conversation = [{ role: "system" as const, content: agent.prompt_compiled }, ...messages];

    let response = "";
    if (provider === "openai") {
      if (!credential)
        throw new HttpError(409, "llm_not_configured", "O modelo não está configurado.");
      response = await completeChat(
        "https://api.openai.com/v1/chat/completions",
        credential,
        resolveEconomyOpenAiModel(agent.llm_model),
        conversation,
      );
    } else if (provider === "deepseek") {
      if (!credential)
        throw new HttpError(409, "llm_not_configured", "O modelo não está configurado.");
      response = await completeChat(
        "https://api.deepseek.com/v1/chat/completions",
        credential,
        normalizeDeepseekModel(agent.llm_model),
        conversation,
      );
    } else {
      const platformKey = getPlatformLlmKey();
      if (!platformKey) throw new Error(`${PLATFORM_LLM_SECRET} is not configured`);
      response = await completeChat(
        PLATFORM_LLM_ENDPOINT,
        platformKey,
        PLATFORM_LLM_MODEL,
        conversation,
      );
    }

    if (!response)
      throw new HttpError(502, "empty_response", "O modelo não retornou conteúdo agora.");
    return jsonResponse(request, 200, { response });
  } catch (error) {
    logEvent("public_simulator_chat_failed", {
      error_type: error instanceof Error ? error.name : typeof error,
    });
    return errorResponse(request, error);
  }
});
