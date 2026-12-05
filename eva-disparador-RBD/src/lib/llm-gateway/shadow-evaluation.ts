import type { ChatProvider } from "./contracts";
import { parseStructuredChatOutput, type StructuredChatOutput } from "./structured-output";

export type ShadowEvaluation = {
  /** The only result that may be returned to the caller/customer. */
  customer: {
    provider: "remote";
    output: StructuredChatOutput;
    elapsedMs: number;
  };
  shadow: {
    provider: "local";
    output: StructuredChatOutput;
    elapsedMs: number;
  } | null;
  shadowError: string | null;
  customerEffect: false;
  externalEffects: false;
};

export type ShadowRun = {
  provider: ChatProvider;
  run: () => Promise<unknown>;
};

/**
 * Runs the approved remote -> local shadow comparison.
 *
 * The local result is deliberately observational: it can never replace the
 * remote result, and local failures do not fail an otherwise healthy chat.
 * This is an in-memory seam; it does not persist prompts/results or perform
 * provider, MCP, dispatch, or other external effects.
 */
export async function evaluateRemoteWithLocalShadow(
  remote: ShadowRun,
  local: ShadowRun,
  timeoutMs = 8_000,
): Promise<ShadowEvaluation> {
  if (remote.provider !== "remote" || local.provider !== "local") {
    throw new Error("LLM_SHADOW_PROVIDER_ORDER_INVALID");
  }
  if (!Number.isInteger(timeoutMs) || timeoutMs < 100 || timeoutMs > 120_000) {
    throw new Error("LLM_TIMEOUT_INVALID");
  }

  const runWithTimeout = async (run: () => Promise<unknown>): Promise<unknown> => {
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

  const startedAt = Date.now();
  const customerOutput = parseStructuredChatOutput(await runWithTimeout(remote.run));
  const customerElapsedMs = Math.max(0, Date.now() - startedAt);

  try {
    const shadowStartedAt = Date.now();
    const shadowOutput = parseStructuredChatOutput(await runWithTimeout(local.run));
    return {
      customer: { provider: "remote", output: customerOutput, elapsedMs: customerElapsedMs },
      shadow: {
        provider: "local",
        output: shadowOutput,
        elapsedMs: Math.max(0, Date.now() - shadowStartedAt),
      },
      shadowError: null,
      customerEffect: false,
      externalEffects: false,
    };
  } catch (error) {
    return {
      customer: { provider: "remote", output: customerOutput, elapsedMs: customerElapsedMs },
      shadow: null,
      shadowError: error instanceof Error ? error.message : "LLM_SHADOW_FAILED",
      customerEffect: false,
      externalEffects: false,
    };
  }
}
