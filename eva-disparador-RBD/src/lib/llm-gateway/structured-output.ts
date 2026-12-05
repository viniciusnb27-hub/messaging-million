import type { ChatProvider } from "./contracts";

export type StructuredChatOutput = {
  answer: string;
  citations: string[];
  confidence?: number;
};

export type ProviderAttempt = {
  provider: ChatProvider;
  output: StructuredChatOutput;
  elapsedMs: number;
  usedFallback: boolean;
};

/** Validate the deliberately small wire contract before anything can be shown to a user. */
export function parseStructuredChatOutput(value: unknown): StructuredChatOutput {
  if (!value || typeof value !== "object" || Array.isArray(value))
    throw new Error("LLM_OUTPUT_INVALID");
  const record = value as Record<string, unknown>;
  if (typeof record.answer !== "string" || record.answer.trim().length === 0) {
    throw new Error("LLM_OUTPUT_ANSWER_REQUIRED");
  }
  if (record.answer.length > 32_000) throw new Error("LLM_OUTPUT_ANSWER_TOO_LARGE");
  const citations = record.citations === undefined ? [] : record.citations;
  if (
    !Array.isArray(citations) ||
    citations.some((item) => typeof item !== "string" || item.length > 2_000)
  ) {
    throw new Error("LLM_OUTPUT_CITATIONS_INVALID");
  }
  if (
    record.confidence !== undefined &&
    (typeof record.confidence !== "number" ||
      !Number.isFinite(record.confidence) ||
      record.confidence < 0 ||
      record.confidence > 1)
  ) {
    throw new Error("LLM_OUTPUT_CONFIDENCE_INVALID");
  }
  return {
    answer: record.answer,
    citations: [...citations],
    ...(record.confidence === undefined ? {} : { confidence: record.confidence }),
  };
}

/** Redacts credentials and common private material before a request leaves EVA. */
export function redactChatContent(content: string): string {
  return content
    .replace(
      /-----BEGIN [^-]+ PRIVATE KEY-----[\s\S]*?-----END [^-]+ PRIVATE KEY-----/gi,
      "[REDACTED_PRIVATE_KEY]",
    )
    .replace(/\b(Bearer\s+)[A-Za-z0-9._~+/=-]+/gi, "$1[REDACTED_TOKEN]")
    .replace(/\b(sk-[A-Za-z0-9_-]{12,}|AIza[\w-]{20,})\b/g, "[REDACTED_API_KEY]")
    .replace(/\b(password|senha|token|api[_ -]?key)\s*[:=]\s*[^\s,;]+/gi, "$1=[REDACTED]");
}
