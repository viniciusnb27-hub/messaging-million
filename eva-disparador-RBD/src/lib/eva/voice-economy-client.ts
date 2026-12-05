import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { supabase } from "@/integrations/supabase/client";
import { createRpcCaller } from "@/lib/eva/rpc";

const rpc = createRpcCaller("eva_voice_economy_rpc_failed");

export type VoiceEconomySettings = {
  maxNewAudiosPerDay: number;
  newAudioEveryNMessages: number;
  maxSeconds: number;
  maxCharsPerDay: number;
  promoteAfter: number;
  matchThreshold: number;
  voiceChosen: boolean;
};

export type VoiceEconomyProduct = {
  id: string;
  code: string;
  name: string;
  enabled: boolean;
  total: number;
  ready: number;
};

export type VoiceEconomyOverview = {
  enabled: boolean;
  voiceId: string | null;
  deviceCount: number;
  settings: VoiceEconomySettings;
  products: VoiceEconomyProduct[];
};

export type VoiceUsageDay = {
  day: string;
  library: number;
  generated: number;
  text: number;
  generatedChars: number;
  libraryChars: number;
};

export type VoiceCostReport = {
  today: VoiceUsageDay;
  days: VoiceUsageDay[];
  library: { total: number; ready: number; auto: number };
};

export type VoiceLibraryRow = {
  id: string;
  intentCode: string;
  category: string;
  question: string;
  text: string;
  voiceStatus: "pending" | "generating" | "ready" | "failed" | "retired";
  origin: "curated" | "auto";
  useCount: number;
  lastUsedAt: string | null;
  productCode: string;
  productId: string;
};

export type ElevenVoice = {
  voiceId: string;
  name: string;
  category: string | null;
  description: string | null;
  language: string | null;
  gender: string | null;
  isPortuguese: boolean;
};

const KEY = "eva-voice-economy";

export function useVoiceEconomyOverview(empresaId: string | null | undefined) {
  return useQuery({
    queryKey: [KEY, "overview", empresaId],
    enabled: Boolean(empresaId),
    queryFn: () =>
      rpc<VoiceEconomyOverview>("eva_voice_economy_overview", { p_empresa_id: empresaId }),
  });
}

export function useVoiceCostReport(empresaId: string | null | undefined) {
  return useQuery({
    queryKey: [KEY, "cost", empresaId],
    enabled: Boolean(empresaId),
    queryFn: () =>
      rpc<VoiceCostReport>("eva_voice_cost_report", { p_empresa_id: empresaId, p_days: 7 }),
    refetchInterval: 60_000,
  });
}

export function useVoiceLibraryList(empresaId: string | null | undefined) {
  return useQuery({
    queryKey: [KEY, "library", empresaId],
    enabled: Boolean(empresaId),
    queryFn: () =>
      rpc<VoiceLibraryRow[]>("eva_voice_library_admin_list", { p_empresa_id: empresaId }),
  });
}

export type VoiceConfigureInput = {
  reason: string;
  enabled?: boolean;
  voiceId?: string;
  maxNewAudiosPerDay?: number;
  newAudioEveryNMessages?: number;
  maxSeconds?: number;
  maxCharsPerDay?: number;
  disabledProductIds?: string[];
};

export function useVoiceEconomyConfigure(empresaId: string | null | undefined) {
  const client = useQueryClient();
  return useMutation({
    mutationFn: async (input: VoiceConfigureInput) => {
      if (!empresaId) throw new Error("voice_economy_empresa_required");
      return rpc<VoiceEconomyOverview>("eva_voice_economy_configure", {
        p_empresa_id: empresaId,
        p_reason: input.reason,
        p_enabled: input.enabled ?? null,
        p_voice_id: input.voiceId ?? null,
        p_max_new_audios_per_day: input.maxNewAudiosPerDay ?? null,
        p_new_audio_every_n_messages: input.newAudioEveryNMessages ?? null,
        p_max_seconds: input.maxSeconds ?? null,
        p_max_chars_per_day: input.maxCharsPerDay ?? null,
        p_promote_after: null,
        p_disabled_product_ids: input.disabledProductIds ?? null,
      });
    },
    onSuccess: () => void client.invalidateQueries({ queryKey: [KEY] }),
  });
}

export function useVoiceLibraryItemAction() {
  const client = useQueryClient();
  return useMutation({
    mutationFn: (input: { itemId: string; action: "remove" | "regenerate" }) =>
      rpc<boolean>("eva_voice_library_item_action", {
        p_item_id: input.itemId,
        p_action: input.action,
      }),
    onSuccess: () => void client.invalidateQueries({ queryKey: [KEY] }),
  });
}

async function invokeVoice<T>(body: Record<string, unknown>): Promise<T> {
  const { data, error } = await supabase.functions.invoke("eva-voice-library-render", { body });
  if (error) throw new Error(error.message || "voice_library_edge_failed");
  return data as T;
}

export function useElevenVoices(enabled: boolean) {
  return useQuery({
    queryKey: [KEY, "voices"],
    enabled,
    staleTime: 10 * 60_000,
    retry: false,
    queryFn: async () =>
      (await invokeVoice<{ voices: ElevenVoice[] }>({ action: "list_voices" })).voices,
  });
}

/** Gera (ou reaproveita do cache) a amostra da voz e devolve um link curto para ouvir. */
export function useVoiceSample() {
  return useMutation({
    mutationFn: async (voiceId: string) =>
      (await invokeVoice<{ url: string }>({ action: "voice_sample", voice_id: voiceId })).url,
  });
}

export function useVoiceItemPreview() {
  return useMutation({
    mutationFn: async (itemId: string) =>
      (await invokeVoice<{ url: string }>({ action: "preview", item_id: itemId })).url,
  });
}

/** Gera os áudios que faltam, 10 por chamada, até acabar (no máximo 8 chamadas). */
export function useRenderVoiceLibrary() {
  const client = useQueryClient();
  return useMutation({
    mutationFn: async () => {
      let rendered = 0;
      let failed = 0;
      for (let round = 0; round < 8; round += 1) {
        const result = await invokeVoice<{ rendered: number; failed: number }>({
          action: "render_mobimedical_library",
          reason: "Gerar a biblioteca de respostas em voz pelo cartão ElevenLabs",
        });
        rendered += result.rendered;
        failed += result.failed;
        if (result.rendered === 0) break;
      }
      return { rendered, failed };
    },
    onSettled: () => void client.invalidateQueries({ queryKey: [KEY] }),
  });
}
