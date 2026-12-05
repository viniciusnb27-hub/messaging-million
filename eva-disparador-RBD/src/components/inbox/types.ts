export type Conversation = {
  id: string;
  agent_id: string;
  device_id: string | null;
  contact_number: string;
  contact_name: string | null;
  status: string;
  agent_paused: boolean;
  last_message_at: string | null;
  agents?: { name: string } | null;
  devices?: { name: string } | null;
};

export type Message = {
  id: string;
  conversation_id: string;
  role: string;
  content: string | null;
  media_url: string | null;
  media_type: string | null;
  created_at: string;
  source_device_id?: string | null;
};

export type Device = { id: string; name: string; phone_number?: string | null };

export type AgentMessageJob = {
  id: string;
  conversation_id: string;
  status: string;
  safe_error: string | null;
  attempt_count: number;
  updated_at: string;
};

/** Colunas lidas de `conversations` para abrir uma conversa (Inbox e cockpit usam as mesmas). */
export const CONVERSATION_COLUMNS =
  "id, agent_id, device_id, contact_number, contact_name, status, agent_paused, last_message_at, agents(name), devices(name)";

export const displayPhone = (raw: string) => raw?.replace(/@s\.whatsapp\.net$/i, "") || "";

export function getConversationStateLabel(conversation: Conversation) {
  if (conversation.agent_paused) return "Atendimento humano";
  if (conversation.status === "transferred") return "Transferida";
  if (conversation.status === "active") return "Agente ativo";
  return conversation.status || "Sem status";
}

export function getConversationStateClass(conversation: Conversation) {
  if (conversation.agent_paused) return "bg-warning";
  if (conversation.status === "active") return "bg-primary";
  if (conversation.status === "transferred") return "bg-info";
  return "bg-muted-foreground";
}
