// Ligações reais do agente de IA do MobiPedidos (Trem 2): OpenAI, medição, áudio (UAZAPI +
// ElevenLabs Scribe) e waitUntil. A lógica fica em pedidos-ai-agent.ts (testada com mocks);
// este arquivo só junta peças já existentes da EVA e não é chamado com a flag desligada.
import type { SupabaseClient } from "https://esm.sh/@supabase/supabase-js@2.49.4";
import {
  createAiHook,
  type AiDeps,
  type AiInboundHook,
  type RpcClient,
} from "./pedidos-ai-agent.ts";
import { withEconomyModelFallback } from "./openai-economy.ts";
import { getPlatformLlmKey, PLATFORM_LLM_ENDPOINT } from "./platformLlm.ts";
import { loadLlmEconomyContext, recordLlmUsage } from "./llm-economy-store.ts";
import {
  EVA_ELEVENLABS_PLATFORM_SECRET_NAME,
  transcribeWithElevenLabs,
} from "./elevenlabs-scribe.ts";
import { decodeEvolutionMediaResponse } from "./evolution-media-response.ts";
import { integrationSpendAllowed } from "./integration-spend-gate.ts";
import { DEFAULT_VOICE_TRANSCRIPTION_MAX_BYTES } from "./voice-transcription.ts";
import { getDeviceCredentials, logEvent } from "./request-security.ts";

const LLM_TIMEOUT_MS = 25_000;
const MEDIA_TIMEOUT_MS = 15_000;

export const pedidosAiEnabled = () => Deno.env.get("EVA_PEDIDOS_AI_ENABLED") === "true";

function httpsOrigin(value: string | null | undefined): string | null {
  try {
    const url = new URL(value?.trim() ?? "");
    return url.protocol === "https:" && !url.username && !url.search && !url.hash
      ? url.origin
      : null;
  } catch {
    return null;
  }
}

async function callOpenAi(body: Record<string, unknown>) {
  const key = getPlatformLlmKey();
  if (!key) return { ok: false as const, status: 0 };
  const startedAt = Date.now();
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), LLM_TIMEOUT_MS);
  try {
    const res = await withEconomyModelFallback(fetch)(PLATFORM_LLM_ENDPOINT, {
      method: "POST",
      headers: { Authorization: `Bearer ${key}`, "Content-Type": "application/json" },
      body: JSON.stringify(body),
      signal: controller.signal,
    });
    if (!res.ok) {
      await res.body?.cancel();
      return { ok: false as const, status: res.status };
    }
    return {
      ok: true as const,
      data: await res.json(),
      model: res.headers.get("x-eva-llm-model") ?? String(body.model),
      latencyMs: Date.now() - startedAt,
    };
  } catch {
    return { ok: false as const, status: 0 };
  } finally {
    clearTimeout(timer);
  }
}

/** Baixa o áudio da UAZAPI em memória e transcreve com o Scribe da plataforma. */
async function transcribeUazapi(
  publicService: SupabaseClient,
  deviceId: string,
  empresaId: string | null,
  audio: { messageId: string; mimeType: string; byteLength?: number; seconds?: number },
): Promise<{ text: string; seconds: number } | null> {
  if (
    Deno.env.get("EVA_VOICE_UAZAPI_MEDIA_FETCH_ENABLED")?.trim() !== "true" ||
    Deno.env.get("EVA_VOICE_UAZAPI_API_VERSION")?.trim() !== "v2"
  )
    return null;
  const origin = httpsOrigin(Deno.env.get("UAZAPI_URL"));
  const credentials = await getDeviceCredentials(publicService, deviceId);
  if (!origin || httpsOrigin(credentials.api_url) !== origin || !credentials.instance_token?.trim())
    return null;
  const maxBytes = audio.byteLength ?? DEFAULT_VOICE_TRANSCRIPTION_MAX_BYTES;
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), MEDIA_TIMEOUT_MS);
  let payload: Record<string, unknown> | null = null;
  try {
    const res = await fetch(`${origin}/message/download`, {
      method: "POST",
      headers: { token: credentials.instance_token.trim(), "content-type": "application/json" },
      body: JSON.stringify({
        id: audio.messageId,
        return_base64: true,
        return_link: false,
        transcribe: false,
      }),
      signal: controller.signal,
    });
    if (!res.ok) return null;
    const declared = Number(res.headers.get("content-length") ?? 0);
    if (declared > Math.ceil(maxBytes / 3) * 4 + 65_536) return null;
    const json = await res.json();
    payload = json && typeof json === "object" ? (json as Record<string, unknown>) : null;
  } catch {
    return null;
  } finally {
    clearTimeout(timer);
  }
  if (!payload) return null;
  const decoded = await decodeEvolutionMediaResponse(
    { base64: payload.base64Data, mimetype: payload.mimetype ?? payload.mimeType },
    {
      declaredMimeType: audio.mimeType,
      maxBytes,
      expectedSha256: null,
      allowSupportedAudioMimeCorrection: true,
    },
  );
  if (decoded.status !== "accepted") return null;
  if (!(await integrationSpendAllowed(publicService as never, empresaId, "elevenlabs")))
    return null;
  const bytes = Uint8Array.from(decoded.bytes);
  const result = await transcribeWithElevenLabs({
    idempotencyKey: `wa:${deviceId}:${audio.messageId}`,
    audio: new Blob([bytes.buffer], { type: decoded.mimeType }),
    mimeType: decoded.mimeType,
    networkAllowed: true,
    evaPlatformApiKey: Deno.env.get(EVA_ELEVENLABS_PLATFORM_SECRET_NAME),
  });
  bytes.fill(0);
  if (result.status !== "succeeded") return null;
  // Sem duração do provedor, estima por tamanho (voz em Opus ~ 2 KB/s), no mínimo 1 s.
  const seconds = audio.seconds ?? Math.max(1, Math.round((audio.byteLength ?? 0) / 2000));
  return { text: result.transcript, seconds };
}

/**
 * Monta o gancho da IA para o inbound do uazapi-webhook.
 * `pedidosService` = cliente com schema pedidos; `publicService` = cliente padrão (service role).
 */
export function buildPedidosAiHook(opts: {
  pedidosService: RpcClient;
  publicService: SupabaseClient;
  reply: (text: string) => Promise<void>;
}): AiInboundHook {
  const runtime = (globalThis as { EdgeRuntime?: { waitUntil?: (t: Promise<unknown>) => void } })
    .EdgeRuntime;
  const economyCache = new Map<string, Awaited<ReturnType<typeof loadLlmEconomyContext>>>();
  const deps: AiDeps = {
    service: opts.pedidosService,
    reply: opts.reply,
    llm: callOpenAi,
    log: (e) => logEvent("pedidos_ai", e),
    schedule: runtime?.waitUntil ? (task) => runtime.waitUntil!(task) : undefined,
    transcribe: (audio, scope) =>
      transcribeUazapi(opts.publicService, scope.deviceId, scope.empresaId, audio),
    recordUsage: async (u) => {
      if (!u.empresaId) return;
      let economy = economyCache.get(u.empresaId);
      if (!economy) {
        economy = await loadLlmEconomyContext(opts.publicService as never, u.empresaId, null);
        economyCache.set(u.empresaId, economy);
      }
      await recordLlmUsage(opts.publicService as never, economy, {
        empresaId: u.empresaId,
        conversationId: null,
        deviceId: u.deviceId,
        purpose: "reply",
        outcome: u.outcome,
        provider: "openai",
        model: u.model,
        inputTokens: u.inputTokens,
        cachedInputTokens: u.cachedInputTokens,
        outputTokens: u.outputTokens,
        latencyMs: u.latencyMs,
        economies: ["prompt_cache", "pedidos_ai"],
      });
    },
  };
  return createAiHook(deps, pedidosAiEnabled());
}
