import type { ChatProvider } from "./contracts";
import { parseStructuredChatOutput, type StructuredChatOutput } from "./structured-output";

export async function withProviderFallback(
  primary: { provider: ChatProvider; run: () => Promise<unknown> },
  fallback: { provider: ChatProvider; run: () => Promise<unknown> } | null,
  timeoutMs = 8_000,
): Promise<{ provider: ChatProvider; output: StructuredChatOutput; usedFallback: boolean }> {
  if (!Number.isInteger(timeoutMs) || timeoutMs < 100 || timeoutMs > 120_000)
    throw new Error("LLM_TIMEOUT_INVALID");
  const attempt = async (run: () => Promise<unknown>) => {
    let timer: ReturnType<typeof setTimeout> | undefined;
    try {
      return await Promise.race([
        run(),
        new Promise<never>((_, reject) => {
          timer = setTimeout(() => reject(new Error("LLM_PROVIDER_TIMEOUT")), timeoutMs);
        }),
      ]);
    } finally {
      if (timer) clearTimeout(timer);
    }
  };
  try {
    return {
      provider: primary.provider,
      output: parseStructuredChatOutput(await attempt(primary.run)),
      usedFallback: false,
    };
  } catch (error) {
    if (!fallback) throw error;
    return {
      provider: fallback.provider,
      output: parseStructuredChatOutput(await attempt(fallback.run)),
      usedFallback: true,
    };
  }
}
