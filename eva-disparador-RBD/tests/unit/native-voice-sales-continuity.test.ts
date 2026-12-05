import { describe, expect, it } from "vitest";
import {
  NATIVE_VOICE_SALES_CONTINUITY_PROMPT,
  hasTranscribedAudio,
  normalizeAgentConversationHistory,
} from "../../supabase/functions/_shared/agent-conversation-context";

describe("native EVA voice sales continuity", () => {
  it("presents a transcribed audio as an ordinary customer message", () => {
    expect(
      normalizeAgentConversationHistory([
        { role: "assistant", content: "A oferta ativa termina com uma pergunta." },
        { role: "user", content: "[Áudio transcrito]\nPreciso pagar agora?" },
      ]),
    ).toEqual([
      { role: "assistant", content: "A oferta ativa termina com uma pergunta." },
      { role: "user", content: "Preciso pagar agora?" },
    ]);
  });

  it("keeps the voice-specific sales rule out of text-only conversations", () => {
    expect(hasTranscribedAudio([{ role: "user", content: "Quero conhecer o plano" }])).toBe(false);
    expect(
      hasTranscribedAudio([{ role: "user", content: "[Áudio transcrito]\nQuero conhecer" }]),
    ).toBe(true);
  });

  it("requires an answer that preserves the offer and advances one sales step", () => {
    expect(NATIVE_VOICE_SALES_CONTINUITY_PROMPT).toContain("Nunca mencione transcrição");
    expect(NATIVE_VOICE_SALES_CONTINUITY_PROMPT).toContain("Preserve a oferta e o produto ativos");
    expect(NATIVE_VOICE_SALES_CONTINUITY_PROMPT).toContain("próximo passo do funil");
    expect(NATIVE_VOICE_SALES_CONTINUITY_PROMPT).not.toContain("TRANSFER_LEAD");
  });
});
