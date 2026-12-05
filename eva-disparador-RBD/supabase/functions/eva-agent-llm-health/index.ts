import { getEconomyOpenAiModel, withEconomyModelFallback } from "../_shared/openai-economy.ts";
import {
  createServiceClient,
  errorResponse,
  handlePreflight,
  HttpError,
  jsonResponse,
  logEvent,
  readValidatedJson,
  requirePost,
  requireUser,
  z,
} from "../_shared/request-security.ts";

const requestSchema = z
  .object({
    action: z.enum(["validate_openai_agents", "probe_openai_completion_capacity"]),
    reason: z.string().trim().min(8).max(240),
  })
  .strict();

type HealthState =
  | "valid"
  | "credential_missing"
  | "credential_invalid"
  | "model_not_authorized"
  | "model_not_found"
  | "rate_limited"
  | "credit_balance_exhausted"
  | "usage_limit_exceeded"
  | "spend_limit_exceeded"
  | "provider_unavailable"
  | "provider_unexpected";

type AgentHealth = {
  agentId: string;
  model: string;
  configuredStatus: string;
  state: HealthState;
  providerStatus: number | null;
  providerCode: string | null;
  providerType: string | null;
};

function readSafeProviderError(payload: unknown): { code: string | null; type: string | null } {
  const error =
    payload && typeof payload === "object" && !Array.isArray(payload)
      ? (payload as { error?: unknown }).error
      : null;
  const value = (key: "code" | "type") =>
    error && typeof error === "object" && !Array.isArray(error)
      ? (error as Record<string, unknown>)[key]
      : null;
  const safe = (candidate: unknown) =>
    typeof candidate === "string" && /^[a-z0-9_.-]{1,80}$/i.test(candidate) ? candidate : null;
  return { code: safe(value("code")), type: safe(value("type")) };
}

function classifyProviderStatus(
  status: number,
  providerCode: string | null,
  providerType: string | null,
): HealthState {
  if (status >= 200 && status < 300) return "valid";
  if (status === 401) return "credential_invalid";
  if (status === 403) return "model_not_authorized";
  if (status === 404) return "model_not_found";
  if (status === 429 && providerCode === "credit_balance_exhausted")
    return "credit_balance_exhausted";
  if (
    status === 429 &&
    (providerCode === "organization_usage_limit_exceeded" || providerType === "insufficient_quota")
  )
    return "usage_limit_exceeded";
  if (
    status === 429 &&
    (providerCode === "organization_spend_limit_exceeded" ||
      providerCode === "project_spend_limit_exceeded")
  )
    return "spend_limit_exceeded";
  if (status === 429) return "rate_limited";
  if (status >= 500) return "provider_unavailable";
  return "provider_unexpected";
}

async function validateAgent(
  service: ReturnType<typeof createServiceClient>,
  agent: { id: string; llm_model: string | null; status: string | null },
  probeCompletion: boolean,
): Promise<AgentHealth> {
  const model = agent.llm_model?.trim() || getEconomyOpenAiModel();
  const { data: credential, error: credentialError } = await service
    .rpc("get_agent_credentials_for_service", { p_agent_id: agent.id })
    .maybeSingle();
  let apiKey = (credential as { llm_api_key?: string | null } | null)?.llm_api_key?.trim();
  if (credentialError || !apiKey) {
    return {
      agentId: agent.id,
      model,
      configuredStatus: agent.status ?? "unknown",
      state: "credential_missing",
      providerStatus: null,
      providerCode: null,
      providerType: null,
    };
  }

  try {
    const response = probeCompletion
      ? await withEconomyModelFallback(fetch)("https://api.openai.com/v1/chat/completions", {
          method: "POST",
          headers: { Authorization: `Bearer ${apiKey}`, "Content-Type": "application/json" },
          body: JSON.stringify({
            model,
            messages: [
              { role: "system", content: "Connection health probe. Reply only OK." },
              { role: "user", content: "OK" },
            ],
            max_completion_tokens: 16,
            temperature: 0,
          }),
          signal: AbortSignal.timeout(10_000),
        })
      : await fetch(`https://api.openai.com/v1/models/${encodeURIComponent(model)}`, {
          method: "GET",
          headers: { Authorization: `Bearer ${apiKey}` },
          signal: AbortSignal.timeout(10_000),
        });
    const providerError = response.ok
      ? { code: null, type: null }
      : readSafeProviderError(await response.json().catch(() => null));
    if (response.ok) await response.body?.cancel();
    return {
      agentId: agent.id,
      model,
      configuredStatus: agent.status ?? "unknown",
      state: classifyProviderStatus(response.status, providerError.code, providerError.type),
      providerStatus: response.status,
      providerCode: providerError.code,
      providerType: providerError.type,
    };
  } catch {
    return {
      agentId: agent.id,
      model,
      configuredStatus: agent.status ?? "unknown",
      state: "provider_unavailable",
      providerStatus: null,
      providerCode: null,
      providerType: null,
    };
  } finally {
    // Credential material is deliberately short-lived and never logged or returned.
    apiKey = "";
  }
}

Deno.serve(async (request) => {
  const preflight = handlePreflight(request);
  if (preflight) return preflight;
  try {
    requirePost(request);
    const actor = await requireUser(request);
    const input = await readValidatedJson(request, requestSchema);
    const service = createServiceClient();
    // The dashboard exposes this read-only control to active C-Level users.
    // Do not derive the role from the JWT: profile state is the authority and
    // remains effective if a session contains stale claims.
    const { data: actorProfile, error: actorProfileError } = await service
      .from("eva_identity_profiles")
      .select("eva_role, status")
      .eq("user_id", actor.id)
      .maybeSingle();
    const isCLevel =
      actorProfile?.status === "active" &&
      (actorProfile.eva_role === "c_level" || actorProfile.eva_role === "master");
    if (actorProfileError || !isCLevel) {
      throw new HttpError(403, "eva_c_level_required", "Controle restrito a C-Level ativo da EVA.");
    }

    const { data: agents, error: agentsError } = await service
      .from("agents")
      .select("id, llm_model, status")
      .eq("llm_provider", "openai")
      .order("id");
    if (agentsError)
      throw new HttpError(
        503,
        "agent_inventory_unavailable",
        "Inventário de agentes indisponível.",
      );

    const probeCompletion = input.action === "probe_openai_completion_capacity";
    const results: AgentHealth[] = [];
    for (const agent of agents ?? []) {
      results.push(
        await validateAgent(
          service,
          {
            id: agent.id,
            llm_model: agent.llm_model,
            status: agent.status,
          },
          probeCompletion,
        ),
      );
    }
    const receiptId = crypto.randomUUID();
    const summary = results.reduce<Record<HealthState, number>>(
      (accumulator, result) => ({
        ...accumulator,
        [result.state]: (accumulator[result.state] ?? 0) + 1,
      }),
      {
        valid: 0,
        credential_missing: 0,
        credential_invalid: 0,
        model_not_authorized: 0,
        model_not_found: 0,
        rate_limited: 0,
        credit_balance_exhausted: 0,
        usage_limit_exceeded: 0,
        spend_limit_exceeded: 0,
        provider_unavailable: 0,
        provider_unexpected: 0,
      },
    );
    logEvent("eva_agent_openai_health_validated", {
      receipt_id: receiptId,
      actor_id: actor.id,
      agent_count: results.length,
      summary,
      reason_length: input.reason.length,
      external_effects: probeCompletion,
      probe_completion: probeCompletion,
    });
    return jsonResponse(request, 200, {
      receiptId,
      action: input.action,
      externalEffects: false,
      results,
      summary,
    });
  } catch (error) {
    return errorResponse(request, error);
  }
});
