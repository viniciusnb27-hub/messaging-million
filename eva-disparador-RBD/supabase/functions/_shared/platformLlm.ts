// Platform LLM: the provider used when an agent has no LLM of its own (legacy
// `llm_provider = "claude"` default) and by internal AI features (variations,
// reports, transfer summaries). OpenAI, authenticated by the OPENAI_API_KEY
// Supabase secret. No secret means no call: callers keep their failure path.

import { ECONOMY_OPENAI_MODEL } from "./openai-economy.ts";

export const PLATFORM_LLM_ENDPOINT = "https://api.openai.com/v1/chat/completions";
export const PLATFORM_LLM_SECRET = "OPENAI_API_KEY";

/** Fast/economical model (replaces gemini-2.5-flash / gemini-3-flash-preview). */
export const PLATFORM_LLM_MODEL = ECONOMY_OPENAI_MODEL;
/** Analysis model for long reports (replaces gemini-2.5-pro). */
export const PLATFORM_LLM_ANALYSIS_MODEL = "gpt-4o";

export function getPlatformLlmKey(): string | null {
  // deno-lint-ignore no-explicit-any
  const value = (globalThis as any).Deno?.env?.get?.(PLATFORM_LLM_SECRET);
  return typeof value === "string" && value.trim() ? value.trim() : null;
}

export class PlatformLlmNotConfiguredError extends Error {
  constructor() {
    super(`${PLATFORM_LLM_SECRET} is not configured`);
    this.name = "PlatformLlmNotConfiguredError";
  }
}

export function requirePlatformLlmKey(): string {
  const key = getPlatformLlmKey();
  if (!key) throw new PlatformLlmNotConfiguredError();
  return key;
}
