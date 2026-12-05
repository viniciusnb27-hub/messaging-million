import type { ChatContextMessage } from "./contracts";

const estimateTokens = (content: string) => Math.ceil(content.trim().length / 4);

export type ContextBudgetResult = {
  messages: ChatContextMessage[];
  estimatedTokens: number;
  omittedMessages: number;
};

// Deterministic, in-memory compaction. It never writes chat content or calls a
// model; a privacy-approved semantic cache can be introduced behind this seam.
export function fitChatContext(
  messages: readonly ChatContextMessage[],
  maxEstimatedTokens: number,
): ContextBudgetResult {
  if (!Number.isInteger(maxEstimatedTokens) || maxEstimatedTokens <= 0) {
    throw new Error("CHAT_CONTEXT_INVALID_BUDGET");
  }

  const system = messages.filter((message) => message.role === "system");
  const rest = messages.filter((message) => message.role !== "system");
  const chosen = [...system];
  let used = chosen.reduce((total, message) => total + estimateTokens(message.content), 0);
  if (used > maxEstimatedTokens) {
    throw new Error("CHAT_CONTEXT_SYSTEM_EXCEEDS_BUDGET");
  }

  for (let index = rest.length - 1; index >= 0; index -= 1) {
    const candidate = rest[index];
    const cost = estimateTokens(candidate.content);
    if (used + cost > maxEstimatedTokens) continue;
    chosen.push(candidate);
    used += cost;
  }

  const sorted = chosen.sort((left, right) => messages.indexOf(left) - messages.indexOf(right));
  return {
    messages: sorted,
    estimatedTokens: used,
    omittedMessages: messages.length - sorted.length,
  };
}
