// Frente 9: analise semanal de conversas ganhas e perdidas (flag eva.conversation_insights, OFF).
// Chamada interna (x-eva-internal-secret). O agendador chama sem empresa_id (job semanal, EVA_CONVERSATION_INSIGHTS_WORKER_ENABLED). Nao envia mensagem, nao altera
// prompt nem template: so grava insights e sugestoes 'pending' para o dono aprovar.
import { serve } from "https://deno.land/std@0.168.0/http/server.ts";
import {
  createServiceClient,
  errorResponse,
  HttpError,
  jsonResponse,
  logEvent,
  readValidatedJson,
  requireInternalRequest,
  requirePost,
  z,
} from "../_shared/request-security.ts";
import {
  ECONOMY_MODEL_HEADER,
  resolveEconomyOpenAiModel,
  withEconomyModelFallback,
} from "../_shared/openai-economy.ts";
import { getPlatformLlmKey, PLATFORM_LLM_ENDPOINT } from "../_shared/platformLlm.ts";
import {
  buildReport,
  buildTranscript,
  costMicroUsd,
  MAX_OUTPUT_TOKENS,
  parseEvaluation,
  parseSuggestions,
  resolveCostCap,
  topLossReasons,
  worstCaseCallCost,
  type EvaluatedRow,
} from "../_shared/conversation-insights.ts";

const Body = z.object({
  // Sem empresa_id (chamada do agendador): analisa as empresas de eva_conversation_insights_targets
  // (ate 3 por execucao, sem analise concluida nos ultimos 6 dias).
  empresa_id: z.string().uuid().optional(),
  days: z.number().int().min(1).max(30).optional(),
  sample_size: z.number().int().min(2).max(40).optional(),
  cost_cap_micro_usd: z.number().int().min(1).optional(),
});

const EVAL_SYSTEM =
  "Você avalia uma conversa de vendas por WhatsApp (Eva, MobiMedical telemedicina). Responda só JSON: " +
  '{"main_objection": string|null, "loss_reason": string|null, "quality_score": 1-5, "stuck_stage": string|null, "summary": string}. ' +
  "quality_score avalia a condução da Eva. stuck_stage é a etapa do funil onde travou (abertura, qualificação, oferta, preço, cadastro, pagamento). " +
  "loss_reason só se a venda foi perdida; frases curtas em português, sem dados pessoais.";

const SUGGEST_SYSTEM =
  "Você é analista comercial. Com base nos motivos de perda e objeções, proponha até 5 ajustes. Responda só JSON: " +
  '{"suggestions":[{"kind":"prompt"|"template","title":string,"suggestion":string}]}. ' +
  "Sugestões objetivas em português, sem dados pessoais. Elas serão revisadas pelo dono; nada é aplicado sozinho.";

type Usage = { prompt_tokens?: number; completion_tokens?: number };

async function chat(key: string, system: string, user: string, model: string) {
  const response = await withEconomyModelFallback(fetch)(PLATFORM_LLM_ENDPOINT, {
    method: "POST",
    signal: AbortSignal.timeout(30_000),
    headers: { Authorization: `Bearer ${key}`, "Content-Type": "application/json" },
    body: JSON.stringify({
      model,
      temperature: 0.2,
      max_tokens: MAX_OUTPUT_TOKENS,
      response_format: { type: "json_object" },
      messages: [
        { role: "system", content: system },
        { role: "user", content: user },
      ],
    }),
  });
  if (!response.ok) throw new HttpError(502, "llm_failed", "A avaliação não foi concluída.");
  const json = (await response.json()) as {
    choices?: Array<{ message?: { content?: string } }>;
    usage?: Usage;
  };
  return {
    text: json.choices?.[0]?.message?.content ?? null,
    model: response.headers.get(ECONOMY_MODEL_HEADER) ?? model,
    tokensIn: json.usage?.prompt_tokens ?? 0,
    tokensOut: json.usage?.completion_tokens ?? 0,
  };
}

type Service = ReturnType<typeof createServiceClient>;

async function analyzeEmpresa(
  service: Service,
  key: string,
  model: string,
  cap: number,
  body: z.infer<typeof Body>,
  empresaId: string,
) {
  const periodEnd = new Date();
  const periodStart = new Date(periodEnd.getTime() - (body.days ?? 7) * 86_400_000);

  const { data: run, error: runError } = await service
    .from("conversation_insight_runs")
    .insert({
      empresa_id: empresaId,
      period_start: periodStart.toISOString(),
      period_end: periodEnd.toISOString(),
      cost_cap_micro_usd: cap,
      model,
    })
    .select("id")
    .single();
  if (runError || !run) throw new HttpError(500, "run_failed", "Não foi possível iniciar.");

  const { data: sample, error: sampleError } = await service.rpc(
    "eva_conversation_insights_sample",
    {
      p_empresa_id: empresaId,
      p_since: periodStart.toISOString(),
      p_limit: body.sample_size ?? 20,
    },
  );
  if (sampleError) {
    await service
      .from("conversation_insight_runs")
      .update({ status: "failed", finished_at: new Date().toISOString() })
      .eq("id", run.id);
    throw new HttpError(500, "sample_failed", "A amostragem falhou.");
  }

  const rows: EvaluatedRow[] = [];
  let spent = 0;
  let capped = false;
  const sampleRows = (sample ?? []) as Array<{
    conversation_id: string;
    outcome: "won" | "lost";
  }>;

  for (const item of sampleRows) {
    const { data: msgs } = await service
      .from("messages")
      .select("role, content")
      .eq("conversation_id", item.conversation_id)
      .order("created_at", { ascending: true })
      .limit(80);
    const transcript = buildTranscript(msgs ?? []);
    if (!transcript) continue;
    const userPrompt = `Desfecho: ${item.outcome === "won" ? "venda ganha" : "venda perdida"}\n\n${transcript}`;
    if (spent + worstCaseCallCost(EVAL_SYSTEM.length + userPrompt.length) > cap) {
      capped = true;
      break;
    }
    const result = await chat(key, EVAL_SYSTEM, userPrompt, model);
    const cost = costMicroUsd(result.tokensIn, result.tokensOut, result.model);
    spent += cost;
    const evaluation = parseEvaluation(result.text);
    if (!evaluation) continue;
    rows.push({ ...evaluation, outcome: item.outcome });
    await service.from("conversation_insights").insert({
      run_id: run.id,
      empresa_id: empresaId,
      conversation_id: item.conversation_id,
      outcome: item.outcome,
      ...evaluation,
      model: result.model,
      tokens_in: result.tokensIn,
      tokens_out: result.tokensOut,
      cost_micro_usd: cost,
    });
  }

  const topLosses = topLossReasons(rows, 5);
  let suggestionCount = 0;
  if (topLosses.length > 0) {
    const prompt = `Principais motivos de perda:\n${topLosses
      .map((t) => `- ${t.reason} (${t.count} conversas, ${t.share}%)`)
      .join("\n")}`;
    if (spent + worstCaseCallCost(SUGGEST_SYSTEM.length + prompt.length) <= cap) {
      const result = await chat(key, SUGGEST_SYSTEM, prompt, model);
      spent += costMicroUsd(result.tokensIn, result.tokensOut, result.model);
      const suggestions = parseSuggestions(result.text);
      if (suggestions.length > 0) {
        await service
          .from("conversation_insight_suggestions")
          .insert(suggestions.map((s) => ({ ...s, run_id: run.id, empresa_id: empresaId })));
        suggestionCount = suggestions.length;
      }
    } else {
      capped = true;
    }
  }

  const report = buildReport({ rows, sampled: sampleRows.length, costMicroUsd: spent, capped });
  await service
    .from("conversation_insight_runs")
    .update({
      status: capped ? "capped" : "completed",
      sampled_count: sampleRows.length,
      evaluated_count: rows.length,
      cost_micro_usd: spent,
      report,
      finished_at: new Date().toISOString(),
    })
    .eq("id", run.id);

  logEvent("conversation_insights_done", {
    evaluated: rows.length,
    cost_micro_usd: spent,
    capped,
    suggestions: suggestionCount,
  });
  return { run_id: run.id as string, report };
}

serve(async (request) => {
  try {
    requirePost(request);
    await requireInternalRequest(request);
    const body = await readValidatedJson(request, Body);
    const service = createServiceClient();

    const { data: enabled, error: flagError } = await service.rpc(
      "eva_conversation_insights_enabled",
    );
    if (flagError) throw new HttpError(503, "flag_unavailable", "Flag indisponível.");
    if (enabled !== true) return jsonResponse(request, 200, { ok: true, skipped: "flag_off" });

    const key = getPlatformLlmKey();
    if (!key)
      throw new HttpError(409, "llm_not_configured", "A chave da LLM não está configurada.");

    const model = resolveEconomyOpenAiModel(null);
    const cap = resolveCostCap(body.cost_cap_micro_usd);
    const empresaIds: string[] = [];
    if (body.empresa_id) {
      empresaIds.push(body.empresa_id);
    } else {
      const { data: targets, error: targetsError } = await service.rpc(
        "eva_conversation_insights_targets",
        { p_days: body.days ?? 7, p_min: 4, p_limit: 3 },
      );
      if (targetsError)
        throw new HttpError(500, "targets_failed", "Não foi possível listar as empresas.");
      for (const t of (targets ?? []) as Array<{ empresa_id: string }>)
        empresaIds.push(t.empresa_id);
    }
    const runs = [];
    for (const empresaId of empresaIds) {
      runs.push(await analyzeEmpresa(service, key, model, cap, body, empresaId));
    }
    if (body.empresa_id) return jsonResponse(request, 200, { ok: true, ...runs[0] });
    return jsonResponse(request, 200, { ok: true, analyzed: runs.length, runs });
  } catch (error) {
    logEvent("conversation_insights_failed", {
      error_type: error instanceof Error ? error.name : typeof error,
    });
    return errorResponse(request, error);
  }
});
