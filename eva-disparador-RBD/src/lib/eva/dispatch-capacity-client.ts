import { evaRpc } from "@/integrations/supabase/rpc";

/** Today's dispatch capacity per prospecting agent (RPC eva_dispatch_capacity_overview). */
export type AgentCapacity = {
  agentId: string;
  agentName: string;
  chipsTotal: number;
  chipsConnected: number;
  dailyCapacity: number;
  usedToday: number;
  pendingContacts: number;
  runningCampaigns: number;
  pausedForChips: number;
  intervalSeconds: number;
};

export type DispatchCapacityOverview = { day: string; agents: AgentCapacity[] };

export function remainingToday(agent: AgentCapacity): number {
  return Math.max(0, agent.dailyCapacity - agent.usedToday);
}

/** Owner's pace per chip ÷ connected chips, never under 5 s (same rule as the processor). */
export function paceSecondsPerMessage(intervalSeconds: number, connectedChips: number): number {
  const interval = Number.isFinite(intervalSeconds) ? Math.max(5, intervalSeconds) : 45;
  const chips = Number.isFinite(connectedChips) ? Math.max(1, Math.floor(connectedChips)) : 1;
  return Math.max(5, Math.ceil(interval / chips));
}

/** Minutes to send what fits today at the current pace; null when nothing can go out. */
export function minutesToDrain(agent: AgentCapacity): number | null {
  if (agent.chipsConnected === 0) return null;
  const sendable = Math.min(agent.pendingContacts, remainingToday(agent));
  if (sendable <= 0) return 0;
  return Math.ceil(
    (sendable * paceSecondsPerMessage(agent.intervalSeconds, agent.chipsConnected)) / 60,
  );
}

export function describeAgentCapacity(agent: AgentCapacity): string {
  if (agent.chipsConnected === 0) return "Nenhum chip conectado: nada sai hoje.";
  const remaining = remainingToday(agent);
  if (agent.pendingContacts === 0) return `Sem contatos na fila. Sobram ${remaining} envios hoje.`;
  if (remaining === 0)
    return `${agent.pendingContacts} na fila, mas os chips já atingiram o limite de hoje.`;
  const minutes = minutesToDrain(agent) ?? 0;
  const fits = Math.min(agent.pendingContacts, remaining);
  const hours =
    minutes >= 60 ? `${Math.floor(minutes / 60)} h ${minutes % 60} min` : `${minutes} min`;
  return fits < agent.pendingContacts
    ? `${fits} de ${agent.pendingContacts} saem hoje (≈ ${hours}); o resto fica para amanhã.`
    : `${fits} na fila saem em ≈ ${hours}.`;
}

export async function fetchDispatchCapacity(empresaId: string): Promise<DispatchCapacityOverview> {
  const { data, error } = await evaRpc("eva_dispatch_capacity_overview", {
    p_empresa_id: empresaId,
  });
  if (error) throw new Error(error.message ?? "Capacidade indisponível.");
  const payload = (data ?? { day: "", agents: [] }) as DispatchCapacityOverview;
  return { day: payload.day, agents: Array.isArray(payload.agents) ? payload.agents : [] };
}
