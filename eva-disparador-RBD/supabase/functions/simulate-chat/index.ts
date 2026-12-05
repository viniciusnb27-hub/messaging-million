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
import { resolveEconomyOpenAiModel, withEconomyModelFallback } from "../_shared/openai-economy.ts";
import {
  getPlatformLlmKey,
  PLATFORM_LLM_ENDPOINT,
  PLATFORM_LLM_MODEL,
} from "../_shared/platformLlm.ts";

const messageSchema = z.object({
  role: z.enum(["user", "assistant", "system"]),
  content: z.string().min(1).max(12_000),
});
const requestSchema = z.object({
  agent_id: z.string().uuid(),
  messages: z.array(messageSchema).min(1).max(50),
  simulation_mode: z.enum(["real", "dryrun", "off"]).optional(),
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
  headers: Record<string, string>,
  model: string,
  messages: Array<{ role: string; content: string }>,
): Promise<string> {
  const fetcher = endpoint.includes("api.openai.com") ? withEconomyModelFallback(fetch) : fetch;
  const response = await fetcher(endpoint, {
    method: "POST",
    headers: { ...headers, "Content-Type": "application/json" },
    body: JSON.stringify({ model, messages, stream: false }),
  });
  const raw = await response.text();
  if (!response.ok) {
    logEvent("simulate_chat_provider_failed", { status: response.status });
    throw new Error("PROVIDER_UNAVAILABLE");
  }
  const parsed = JSON.parse(raw) as { choices?: Array<{ message?: { content?: string } }> };
  return parsed.choices?.[0]?.message?.content?.trim() ?? "";
}

Deno.serve(async (request) => {
  const preflight = handlePreflight(request);
  if (preflight) return preflight;

  try {
    const user = await requireUser(request);
    const {
      agent_id,
      messages,
      simulation_mode = "off",
    } = await readValidatedJson(request, requestSchema);
    const supabase = createServiceClient();
    await requireOwnedRecord(supabase, "agents", agent_id, user.id);

    const { data: agent, error } = await supabase
      .from("agents")
      .select("id, llm_provider, llm_model, prompt_compiled")
      .eq("id", agent_id)
      .single();
    if (error || !agent?.prompt_compiled) throw new Error("AGENT_NOT_CONFIGURED");

    const { data: credential } = await supabase
      .rpc("get_agent_credentials_for_service", { p_agent_id: agent_id })
      .maybeSingle();
    const agentCredential = credential as { llm_api_key?: string | null } | null;
    const provider = agent.llm_provider || "claude";
    const assembled = [
      {
        role: "system",
        content: `${agent.prompt_compiled}\n\nDATA E HORA ATUAL (America/Sao_Paulo): ${new Intl.DateTimeFormat("pt-BR", { timeZone: "America/Sao_Paulo", dateStyle: "full", timeStyle: "short" }).format(new Date())}.`,
      },
      ...messages,
    ];

    let response = "";
    if (provider === "deepseek") {
      if (!agentCredential?.llm_api_key)
        return jsonResponse(request, 409, {
          error: { code: "llm_not_configured", message: "A chave da LLM não está configurada." },
        });
      response = await completeChat(
        "https://api.deepseek.com/v1/chat/completions",
        { Authorization: `Bearer ${agentCredential.llm_api_key}` },
        normalizeDeepseekModel(agent.llm_model),
        assembled,
      );
    } else if (provider === "openai") {
      if (!agentCredential?.llm_api_key)
        return jsonResponse(request, 409, {
          error: { code: "llm_not_configured", message: "A chave da LLM não está configurada." },
        });
      response = await completeChat(
        "https://api.openai.com/v1/chat/completions",
        { Authorization: `Bearer ${agentCredential.llm_api_key}` },
        resolveEconomyOpenAiModel(agent.llm_model),
        assembled,
      );
    } else {
      const platformKey = getPlatformLlmKey();
      if (!platformKey)
        return jsonResponse(request, 409, {
          error: { code: "llm_not_configured", message: "A chave da LLM não está configurada." },
        });
      response = await completeChat(
        PLATFORM_LLM_ENDPOINT,
        { Authorization: `Bearer ${platformKey}` },
        PLATFORM_LLM_MODEL,
        assembled,
      );
    }

    if (!response)
      return jsonResponse(request, 502, {
        error: { code: "empty_response", message: "A LLM não retornou conteúdo." },
      });
    return jsonResponse(request, 200, { response, tool_log: [], simulation_mode });
  } catch (error) {
    logEvent("simulate_chat_failed", {
      error_type: error instanceof Error ? error.name : typeof error,
    });
    return errorResponse(request, error);
  }
});
