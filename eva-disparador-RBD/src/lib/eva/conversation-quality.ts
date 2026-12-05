import { createRpcCaller } from "@/lib/eva/rpc";

const rpc = createRpcCaller("conversation_quality_failed");

export type LowScoreConversation = {
  id: string;
  conversationId: string;
  outcome: "won" | "lost";
  qualityScore: number | null;
  mainObjection: string | null;
  lossReason: string | null;
  stuckStage: string | null;
  summary: string | null;
  createdAt: string;
};

export type PendingSuggestion = {
  id: string;
  kind: "prompt" | "template";
  title: string;
  suggestion: string;
  createdAt: string;
};

export type ConversationQualityView = {
  analyzed: number;
  avgScore: number | null;
  topObjection: string | null;
  topObjectionCount: number;
  lastRunAt: string | null;
  lowScore: LowScoreConversation[];
  suggestions: PendingSuggestion[];
};

type Raw = Partial<ConversationQualityView> | null;

export async function fetchConversationQuality(
  empresaId: string,
  days = 30,
): Promise<ConversationQualityView> {
  const data = await rpc<Raw>("eva_conversation_insights_overview", {
    p_empresa_id: empresaId,
    p_days: days,
  });
  return {
    analyzed: data?.analyzed ?? 0,
    avgScore: data?.avgScore ?? null,
    topObjection: data?.topObjection ?? null,
    topObjectionCount: data?.topObjectionCount ?? 0,
    lastRunAt: data?.lastRunAt ?? null,
    lowScore: data?.lowScore ?? [],
    suggestions: data?.suggestions ?? [],
  };
}

export async function decideSuggestion(
  suggestionId: string,
  decision: "approved" | "rejected",
): Promise<boolean> {
  return rpc<boolean>("eva_conversation_insight_suggestion_decide", {
    p_suggestion_id: suggestionId,
    p_decision: decision,
  });
}
