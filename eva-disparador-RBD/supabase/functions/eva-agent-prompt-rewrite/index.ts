import {
  getEconomyOpenAiModel,
  outputTokenBudget,
  withEconomyModelFallback,
} from "../_shared/openai-economy.ts";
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

// Reescreve o texto de um agente a partir de um pedido em linguagem natural ("fale mais curto").
// Só PROPÕE: nunca grava. Quem salva é a tela, depois que a Diretoria vê ANTES x DEPOIS.
const requestSchema = z
  .object({
    empresa_id: z.string().uuid(),
    agent_id: z.string().uuid(),
    instruction: z.string().trim().min(5).max(1000),
    current_prompt: z.string().max(20000),
  })
  .strict();

const AGENT_EDITOR_NATURAL_FLAG = "eva.agentes_editor_natural";

function agentEditorNaturalFlagOn(status: unknown): boolean {
  const flags = (status as { flags?: unknown } | null)?.flags;
  if (!Array.isArray(flags)) return false;
  const entry = flags.find(
    (item) => (item as { flagKey?: unknown } | null)?.flagKey === AGENT_EDITOR_NATURAL_FLAG,
  ) as { enabled?: unknown } | undefined;
  return entry?.enabled === true;
}

const SYSTEM =
  "Você edita instruções de agentes de WhatsApp de uma empresa brasileira. Receba o TEXTO ATUAL e um PEDIDO de mudança. " +
  "Devolva o texto COMPLETO já alterado, em português do Brasil, mudando só o que o pedido exige e preservando " +
  "regras, preços, links, variáveis {{assim}} e limites do texto original. Não invente preço, prazo, desconto nem promessa. " +
  "Responda apenas com o texto novo, sem explicações e sem aspas.";

Deno.serve(async (request) => {
  const preflight = handlePreflight(request);
  if (preflight) return preflight;
  try {
    requirePost(request);
    const actor = await requireUser(request);
    const input = await readValidatedJson(request, requestSchema);
    const service = createServiceClient();

    const { data: profile } = await service
      .from("eva_identity_profiles")
      .select("eva_role, status")
      .eq("user_id", actor.id)
      .maybeSingle();
    const isCLevel =
      profile?.status === "active" &&
      (profile.eva_role === "c_level" || profile.eva_role === "master");
    if (!isCLevel) {
      throw new HttpError(403, "eva_c_level_required", "Só a Diretoria pode editar o texto.");
    }
    const { data: member } = await service
      .from("crm_empresa_members")
      .select("user_id")
      .eq("user_id", actor.id)
      .eq("empresa_id", input.empresa_id)
      .eq("active", true)
      .maybeSingle();
    if (!member) throw new HttpError(403, "empresa_forbidden", "Empresa não permitida.");
    const { data: agent } = await service
      .from("agents")
      .select("id, empresa_id")
      .eq("id", input.agent_id)
      .maybeSingle();
    if (!agent || agent.empresa_id !== input.empresa_id) {
      throw new HttpError(404, "agent_not_found", "Este agente não está mais disponível.");
    }
    // A flag vale no servidor: desligada, nada chega ao provedor de IA.
    const { data: flagStatus, error: flagError } = await service.rpc(
      "eva_admin_feature_flag_status",
      { p_empresa_id: input.empresa_id },
    );
    if (flagError) throw new HttpError(503, "flag_unavailable", "Flag indisponível.");
    if (!agentEditorNaturalFlagOn(flagStatus)) {
      throw new HttpError(
        403,
        "agent_editor_disabled",
        "O editor de agentes ainda não está liberado para esta empresa.",
      );
    }

    const apiKey = Deno.env.get("OPENAI_API_KEY");
    if (!apiKey) {
      throw new HttpError(503, "llm_not_configured", "A IA não está configurada neste ambiente.");
    }
    const model = getEconomyOpenAiModel();
    const response = await withEconomyModelFallback(fetch)(
      "https://api.openai.com/v1/chat/completions",
      {
        method: "POST",
        headers: { Authorization: `Bearer ${apiKey}`, "Content-Type": "application/json" },
        body: JSON.stringify({
          model,
          temperature: 0.2,
          max_tokens: outputTokenBudget(model, 3000),
          messages: [
            { role: "system", content: SYSTEM },
            {
              role: "user",
              content: `TEXTO ATUAL:\n${input.current_prompt}\n\nPEDIDO:\n${input.instruction}`,
            },
          ],
        }),
        signal: AbortSignal.timeout(45_000),
      },
    );
    if (!response.ok) {
      await response.body?.cancel();
      throw new HttpError(502, "llm_unavailable", "A IA não respondeu agora. Tente de novo.");
    }
    const payload = await response.json();
    const proposal = String(payload?.choices?.[0]?.message?.content ?? "").trim();
    if (!proposal || proposal.length > 20000) {
      throw new HttpError(502, "llm_empty", "A IA não devolveu um texto válido. Tente de novo.");
    }
    logEvent("eva_agent_prompt_rewrite", {
      actor_id: actor.id,
      agent_id: input.agent_id,
      model,
      instruction_length: input.instruction.length,
      external_effects: false,
    });
    return jsonResponse(request, 200, { proposal, model, externalEffects: false });
  } catch (error) {
    return errorResponse(request, error);
  }
});
