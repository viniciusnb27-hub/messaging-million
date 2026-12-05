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
import {
  checkFlowProposal,
  FLOW_NODE_TYPES,
  type FlowRewriteGraph,
} from "../_shared/flow-rewrite-check.ts";

// Propõe uma alteração do desenho do Flow a partir de um pedido em linguagem natural.
// Só PROPÕE: nunca grava e nunca publica. A tela mostra ANTES x DEPOIS e, só se a pessoa
// clicar em Aplicar, a proposta entra no RASCUNHO. A proposta passa pela conferência de
// segurança (caixa inexistente, mensagem sem WhatsApp validado, SAIR) antes de sair daqui.
const requestSchema = z
  .object({
    empresa_id: z.string().uuid(),
    flow_id: z.string().uuid(),
    instruction: z.string().trim().min(5).max(1000),
    graph: z
      .object({
        nodes: z.array(z.record(z.string(), z.unknown())).max(60),
        edges: z.array(z.record(z.string(), z.unknown())).max(150),
      })
      .passthrough(),
  })
  .strict();

const FLOW_EDITAR_NATURAL_FLAG = "eva.flow_editar_natural";

function flowEditarNaturalFlagOn(status: unknown): boolean {
  const flags = (status as { flags?: unknown } | null)?.flags;
  if (!Array.isArray(flags)) return false;
  const entry = flags.find(
    (item) => (item as { flagKey?: unknown } | null)?.flagKey === FLOW_EDITAR_NATURAL_FLAG,
  ) as { enabled?: unknown } | undefined;
  return entry?.enabled === true;
}

const SYSTEM =
  "Você edita o desenho de um Flow de vendas por WhatsApp de uma empresa brasileira. Receba o FLOW ATUAL (JSON com nodes e edges) e um PEDIDO. " +
  "Devolva o Flow COMPLETO já alterado, como um JSON com as chaves nodes e edges, mudando só o que o pedido exige. " +
  `Tipos de caixa permitidos: ${FLOW_NODE_TYPES.join(", ")}. Nunca invente outro tipo. ` +
  "Mantenha os ids das caixas que continuam; caixas novas ganham ids curtos novos. Toda seta aponta para caixas que existem; condição usa sim ou nao. " +
  "Toda caixa de mensagem de WhatsApp mantém exige_whatsapp_validado igual a true e o aviso para responder SAIR no texto. " +
  "Não invente preço, prazo, desconto nem promessa. Textos em português do Brasil. Responda apenas com o JSON.";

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
      throw new HttpError(403, "eva_c_level_required", "Só a Diretoria pode editar o Flow.");
    }
    const { data: member } = await service
      .from("crm_empresa_members")
      .select("user_id")
      .eq("user_id", actor.id)
      .eq("empresa_id", input.empresa_id)
      .eq("active", true)
      .maybeSingle();
    if (!member) throw new HttpError(403, "empresa_forbidden", "Empresa não permitida.");
    const { data: flow } = await service
      .from("eva_flows")
      .select("id, empresa_id")
      .eq("id", input.flow_id)
      .maybeSingle();
    if (!flow || flow.empresa_id !== input.empresa_id) {
      throw new HttpError(404, "flow_not_found", "Este Flow não está mais disponível.");
    }
    // A flag vale no servidor: desligada, nada chega ao provedor de IA.
    const { data: flagStatus, error: flagError } = await service.rpc(
      "eva_admin_feature_flag_status",
      { p_empresa_id: input.empresa_id },
    );
    if (flagError) throw new HttpError(503, "flag_unavailable", "Flag indisponível.");
    if (!flowEditarNaturalFlagOn(flagStatus)) {
      throw new HttpError(
        403,
        "flow_editor_disabled",
        "O editor do Flow por pedido ainda não está liberado para esta empresa.",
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
          max_tokens: outputTokenBudget(model, 6000),
          response_format: { type: "json_object" },
          messages: [
            { role: "system", content: SYSTEM },
            {
              role: "user",
              content: `FLOW ATUAL:\n${JSON.stringify({ nodes: input.graph.nodes, edges: input.graph.edges })}\n\nPEDIDO:\n${input.instruction}`,
            },
          ],
        }),
        signal: AbortSignal.timeout(60_000),
      },
    );
    if (!response.ok) {
      await response.body?.cancel();
      throw new HttpError(502, "llm_unavailable", "A IA não respondeu agora. Tente de novo.");
    }
    const payload = await response.json();
    const content = String(payload?.choices?.[0]?.message?.content ?? "").trim();
    let parsed: unknown = null;
    try {
      parsed = JSON.parse(content);
    } catch {
      parsed = null;
    }
    if (!parsed) {
      throw new HttpError(
        502,
        "llm_empty",
        "A IA não devolveu uma proposta válida. Tente de novo.",
      );
    }
    const check = checkFlowProposal(parsed, input.graph as unknown as FlowRewriteGraph);
    if (!check.ok) {
      logEvent("eva_flow_rewrite_refused", {
        actor_id: actor.id,
        flow_id: input.flow_id,
        code: check.code,
        external_effects: false,
      });
      throw new HttpError(422, check.code, check.message);
    }
    logEvent("eva_flow_rewrite", {
      actor_id: actor.id,
      flow_id: input.flow_id,
      model,
      instruction_length: input.instruction.length,
      external_effects: false,
    });
    return jsonResponse(request, 200, { proposal: check.graph, model, externalEffects: false });
  } catch (error) {
    return errorResponse(request, error);
  }
});
