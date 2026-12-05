import { serve } from "https://deno.land/std@0.168.0/http/server.ts";
import {
  consumeUserRateLimit,
  createServiceClient,
  errorResponse,
  fetchWithTimeout,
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
  getPlatformLlmKey,
  PLATFORM_LLM_ENDPOINT,
  PLATFORM_LLM_MODEL,
} from "../_shared/platformLlm.ts";

const requestSchema = z
  .object({
    message: z.string().trim().min(1).max(4_000),
    count: z.number().int().min(1).max(4),
  })
  .strict();

function parseVariations(value: unknown, requestedCount: number): string[] {
  if (!Array.isArray(value)) return [];
  return value
    .filter((item): item is string => typeof item === "string")
    .map((item) => item.trim())
    .filter(Boolean)
    .slice(0, requestedCount);
}

serve(async (request) => {
  const preflight = handlePreflight(request);
  if (preflight) return preflight;

  try {
    requirePost(request);
    const user = await requireUser(request);
    const input = await readValidatedJson(request, requestSchema);
    const service = createServiceClient();
    await consumeUserRateLimit(service, user.id, "generate-variations", 12, 60);

    const apiKey = getPlatformLlmKey();
    if (!apiKey) {
      throw new HttpError(
        500,
        "missing_configuration",
        "A geração de variações não está configurada.",
      );
    }

    const response = await fetchWithTimeout(
      PLATFORM_LLM_ENDPOINT,
      {
        method: "POST",
        headers: { Authorization: `Bearer ${apiKey}`, "Content-Type": "application/json" },
        body: JSON.stringify({
          model: PLATFORM_LLM_MODEL,
          messages: [
            {
              role: "system",
              content:
                "Você é um especialista em copywriting para WhatsApp. Retorne apenas um JSON array de strings, sem markdown.",
            },
            {
              role: "user",
              content: `Crie ${input.count} variações da seguinte mensagem de WhatsApp para prospecção fria. Preserve objetivo, tom e as variáveis {{nome_contato}}, {{nome_agente}} e {{empresa}} quando aplicáveis. Retorne apenas um JSON array de strings.\n\nMensagem original: ${input.message}`,
            },
          ],
        }),
      },
      45_000,
    );

    if (!response.ok) {
      logEvent("generate_variations_failed", { status: response.status, user_id: user.id });
      if (response.status === 429) {
        throw new HttpError(
          429,
          "provider_rate_limited",
          "O provedor atingiu o limite. Tente novamente em instantes.",
        );
      }
      throw new HttpError(502, "provider_unavailable", "A geração está indisponível no momento.");
    }

    const payload: unknown = await response.json();
    const content =
      typeof payload === "object" &&
      payload !== null &&
      Array.isArray((payload as { choices?: unknown }).choices) &&
      typeof (payload as { choices: Array<{ message?: { content?: unknown } }> }).choices[0]
        ?.message?.content === "string"
        ? (payload as { choices: Array<{ message: { content: string } }> }).choices[0].message
            .content
        : "[]";
    const json = content.match(/\[[\s\S]*\]/)?.[0];
    let parsed: unknown = [];
    try {
      parsed = json ? JSON.parse(json) : [];
    } catch {
      logEvent("generate_variations_invalid_provider_response", { user_id: user.id });
    }
    const variations = parseVariations(parsed, input.count);
    if (variations.length === 0) {
      throw new HttpError(
        502,
        "invalid_provider_response",
        "O provedor retornou uma resposta inválida.",
      );
    }

    logEvent("generate_variations_completed", { user_id: user.id, count: variations.length });
    return jsonResponse(request, 200, { variations });
  } catch (error) {
    return errorResponse(request, error);
  }
});
