/**
 * Limite de gasto por integração (F14, item 36): antes de gastar com LLM ou voz, pergunta ao banco
 * (`eva_integration_spend_gate`) se a integração da empresa foi pausada por estourar o limite.
 *
 * Custo mínimo e seguro:
 * - sem EVA_INTEGRATION_SPEND_GATE_ENABLED=true (padrão) não faz nenhuma chamada ao banco;
 * - a resposta fica em memória por 60 s por empresa e integração;
 * - qualquer erro do banco libera (a pausa é proteção de custo, nunca derruba o atendimento).
 */

export type SpendGateClient = {
  rpc(
    fn: string,
    args: Record<string, unknown>,
  ): PromiseLike<{ data: unknown; error: { message?: string } | null }>;
};

const TTL_MS = 60_000;
const cache = new Map<string, { at: number; allowed: boolean }>();

export function resetIntegrationSpendGateCache() {
  cache.clear();
}

/** Chave de gasto do provedor de LLM do agente (as mesmas chaves da tela de limites). */
export function spendKeyForLlmProvider(provider: string | null | undefined): string {
  switch ((provider ?? "").toLowerCase()) {
    case "deepseek":
      return "deepseek";
    case "gemini":
    case "google":
      return "gemini";
    case "claude":
    case "anthropic":
      return "anthropic";
    default:
      return "openai";
  }
}

export async function integrationSpendAllowed(
  client: SpendGateClient,
  empresaId: string | null | undefined,
  integrationKey: string,
  options: { enabled?: boolean; now?: number } = {},
): Promise<boolean> {
  const enabled =
    options.enabled ??
    (typeof Deno !== "undefined" && Deno.env.get("EVA_INTEGRATION_SPEND_GATE_ENABLED") === "true");
  if (!enabled || !empresaId) return true;
  const now = options.now ?? Date.now();
  const cacheKey = `${empresaId}:${integrationKey}`;
  const hit = cache.get(cacheKey);
  if (hit && now - hit.at < TTL_MS) return hit.allowed;
  try {
    const { data, error } = await client.rpc("eva_integration_spend_gate", {
      p_empresa: empresaId,
      p_key: integrationKey,
    });
    if (error) return true;
    const allowed = data !== false;
    cache.set(cacheKey, { at: now, allowed });
    return allowed;
  } catch {
    return true;
  }
}
