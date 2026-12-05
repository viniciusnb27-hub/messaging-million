// Server-side LLM fallback that reuses the agent's own LLM (provider/model/api_key).
// Called by both the simulator (via extract-lead-data edge fn) and process-message.

import { logEvent } from "./request-security.ts";
import {
  redactCpfCandidatesForModel,
  redactCpfCandidatesInHistory,
} from "./clinic-whatsapp-video-session.ts";
import { fetchRedactedLlmPayload } from "./clinic-llm-boundary.ts";
import { withEconomyModelFallback, resolveEconomyOpenAiModel } from "./openai-economy.ts";
import { getPlatformLlmKey, PLATFORM_LLM_ENDPOINT, PLATFORM_LLM_MODEL } from "./platformLlm.ts";

export type LeadField = "name" | "cpf" | "email" | "birth_date";

type ChatMsg = { role: "user" | "assistant" | "system"; content: string };

export type ExtractParams = {
  history: ChatMsg[];
  required_fields: string[];
  current_data: Record<string, string>;
  llm_provider?: string | null;
  llm_model?: string | null;
  llm_api_key?: string | null;
};

function endpointFor(provider?: string | null): {
  url: string;
  key?: string;
  model: string;
  usePlatform: boolean;
} {
  const p = (provider || "").toLowerCase().trim();
  if (p === "openai") {
    return {
      url: "https://api.openai.com/v1/chat/completions",
      model: resolveEconomyOpenAiModel(),
      usePlatform: false,
    };
  }
  if (p === "deepseek") {
    return {
      url: "https://api.deepseek.com/v1/chat/completions",
      model: "deepseek-chat",
      usePlatform: false,
    };
  }
  return {
    url: PLATFORM_LLM_ENDPOINT,
    model: PLATFORM_LLM_MODEL,
    usePlatform: true,
  };
}

function buildPrompt(
  history: ChatMsg[],
  required: string[],
  current: Record<string, string>,
): string {
  const tail = history
    .slice(-10)
    .map(
      (m) => `${m.role === "user" ? "LEAD" : m.role === "assistant" ? "IA" : "SYS"}: ${m.content}`,
    )
    .join("\n");
  return [
    "Você é um extrator determinístico. Analise APENAS o diálogo abaixo e retorne um JSON válido com os campos pedidos.",
    "Regras:",
    "- Só preencha um campo se o LEAD tiver dito com clareza. Em dúvida, retorne null para aquele campo.",
    "- NÃO invente, NÃO deduza a partir do contexto genérico.",
    "- cpf: apenas dígitos (11).",
    "- birth_date: formato YYYY-MM-DD.",
    "- name: nome completo (pelo menos 2 palavras) só se o lead informou o próprio nome.",
    "- email: minúsculo.",
    `Campos requeridos: ${required.join(", ")}.`,
    `Já capturados (não precisa reconfirmar, mas pode corrigir se o lead deu novo valor): ${JSON.stringify(current)}.`,
    "",
    "DIÁLOGO:",
    tail,
    "",
    'Responda EXCLUSIVAMENTE JSON no formato: {"name": string|null, "cpf": string|null, "birth_date": string|null, "email": string|null}',
  ].join("\n");
}

function validate(field: string, raw: unknown): string | null {
  if (typeof raw !== "string") return null;
  const v = raw.trim();
  if (!v) return null;
  if (field === "cpf") {
    const d = v.replace(/\D/g, "");
    return d.length === 11 ? d : null;
  }
  if (field === "name") {
    return v.split(/\s+/).filter(Boolean).length >= 2 ? v : null;
  }
  if (field === "email") {
    return /^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(v) ? v.toLowerCase() : null;
  }
  if (field === "birth_date") {
    return /^\d{4}-\d{2}-\d{2}$/.test(v) ? v : null;
  }
  return v;
}

export async function extractWithAgentLLM(params: ExtractParams): Promise<Record<string, string>> {
  const { history, required_fields, current_data } = params;
  if (!Array.isArray(history) || history.length === 0) return {};

  const { url, model, usePlatform } = endpointFor(params.llm_provider);
  const authKey = usePlatform ? getPlatformLlmKey() : params.llm_api_key;
  if (!authKey) {
    logEvent("lead_llm_credential_missing", { provider: params.llm_provider ?? "unknown" });
    return {};
  }

  // OpenAI passa pela política econômica (só gpt-6-luna); o llm_model antigo do agente não fura a regra.
  const chosenModel =
    usePlatform || (params.llm_provider || "").toLowerCase().trim() === "openai"
      ? model
      : params.llm_model || model;
  const safeHistory = redactCpfCandidatesInHistory(history);
  const safeCurrentData = Object.fromEntries(
    Object.entries(current_data).map(([field, value]) => [
      field,
      redactCpfCandidatesForModel(value),
    ]),
  );
  const prompt = buildPrompt(safeHistory, required_fields, safeCurrentData);

  const body: Record<string, unknown> = {
    model: chosenModel,
    messages: [
      { role: "system", content: "Retorne apenas JSON válido, sem prosa, sem markdown." },
      { role: "user", content: prompt },
    ],
    response_format: { type: "json_object" },
    temperature: 0,
  };

  try {
    const res = await fetchRedactedLlmPayload(
      usePlatform || (params.llm_provider ?? "").toLowerCase().trim() === "openai"
        ? withEconomyModelFallback(fetch)
        : fetch,
      url,
      {
        method: "POST",
        headers: {
          "Content-Type": "application/json",
          Authorization: `Bearer ${authKey}`,
        },
      },
      body,
    );
    if (!res.ok) {
      logEvent("lead_llm_request_failed", { status: res.status });
      return {};
    }
    const data = await res.json();
    const content: string = data?.choices?.[0]?.message?.content ?? "";
    const m = content.match(/\{[\s\S]*\}/);
    if (!m) return {};
    const parsed = JSON.parse(m[0]);
    const out: Record<string, string> = {};
    for (const f of required_fields) {
      if (current_data[f]) continue; // already have it
      const v = validate(f, parsed[f]);
      if (v) out[f] = v;
    }
    return out;
  } catch (e) {
    logEvent("lead_llm_request_failed", { error_type: e instanceof Error ? e.name : "unknown" });
    return {};
  }
}
