// W7: resumo diário curto do Supervisor do Flow (flag eva.supervisor_resumo_ia, DESLIGADA).
// Chamada interna (x-eva-internal-secret) pelo agendador, uma vez por dia (EVA_SUPERVISOR_RESUMO_WORKER_ENABLED).
// A RPC eva_supervisor_resumo_pendentes só devolve empresas com as flags ligadas e sem resumo no dia, e só com
// contagens e títulos de checagem. A IA (gpt-4o-mini, _shared/openai-economy.ts) apenas resume; nada é enviado a
// ninguém e nenhuma correção é feita aqui.
import { serve } from "https://deno.land/std@0.168.0/http/server.ts";
import {
  createServiceClient,
  errorResponse,
  fetchWithTimeout,
  HttpError,
  jsonResponse,
  logEvent,
  requireInternalRequest,
  requirePost,
} from "../_shared/request-security.ts";
import { resolveEconomyOpenAiModel } from "../_shared/openai-economy.ts";
import { getPlatformLlmKey, PLATFORM_LLM_ENDPOINT } from "../_shared/platformLlm.ts";
import {
  buildResumoPrompt,
  parseResumoItems,
  sanitizeResumo,
  SUPERVISOR_RESUMO_MAX_ITEMS,
  SUPERVISOR_RESUMO_MAX_TOKENS,
  SUPERVISOR_RESUMO_SYSTEM,
} from "../_shared/supervisor-resumo.ts";

type Usage = { prompt_tokens?: number; completion_tokens?: number };

async function resumir(key: string, model: string, prompt: string) {
  const response = await fetchWithTimeout(
    PLATFORM_LLM_ENDPOINT,
    {
      method: "POST",
      headers: { Authorization: `Bearer ${key}`, "Content-Type": "application/json" },
      body: JSON.stringify({
        model,
        temperature: 0.2,
        max_tokens: SUPERVISOR_RESUMO_MAX_TOKENS,
        messages: [
          { role: "system", content: SUPERVISOR_RESUMO_SYSTEM },
          { role: "user", content: prompt },
        ],
      }),
    },
    30_000,
  );
  if (!response.ok) throw new HttpError(502, "llm_failed", "O resumo não foi concluído.");
  const json = (await response.json()) as {
    choices?: Array<{ message?: { content?: string } }>;
    usage?: Usage;
  };
  return {
    text: sanitizeResumo(json.choices?.[0]?.message?.content),
    tokensIn: json.usage?.prompt_tokens ?? 0,
    tokensOut: json.usage?.completion_tokens ?? 0,
  };
}

serve(async (request) => {
  try {
    requirePost(request);
    await requireInternalRequest(request);
    const service = createServiceClient();

    const { data, error } = await service.rpc("eva_supervisor_resumo_pendentes", {
      p_limit: SUPERVISOR_RESUMO_MAX_ITEMS,
    });
    if (error)
      throw new HttpError(503, "pendentes_indisponivel", "Não foi possível listar os resumos.");
    const items = parseResumoItems(data);
    if (items.length === 0)
      return jsonResponse(request, 200, { ok: true, skipped: "nada_a_resumir" });

    const key = getPlatformLlmKey();
    if (!key)
      throw new HttpError(409, "llm_not_configured", "A chave da LLM não está configurada.");
    const model = resolveEconomyOpenAiModel(null);

    let gravados = 0;
    for (const item of items) {
      const result = await resumir(key, model, buildResumoPrompt(item));
      if (!result.text) continue;
      const { error: saveError } = await service.rpc("eva_supervisor_resumo_gravar", {
        p_empresa: item.empresa_id,
        p_dia: item.dia,
        p_texto: result.text,
        p_model: model,
        p_tokens_in: result.tokensIn,
        p_tokens_out: result.tokensOut,
      });
      if (saveError) throw new HttpError(500, "gravar_falhou", "Não foi possível gravar o resumo.");
      gravados += 1;
    }
    logEvent("supervisor_resumo_done", { empresas: items.length, gravados });
    return jsonResponse(request, 200, { ok: true, gravados });
  } catch (error) {
    logEvent("supervisor_resumo_failed", {
      error_type: error instanceof Error ? error.name : typeof error,
    });
    return errorResponse(request, error);
  }
});
