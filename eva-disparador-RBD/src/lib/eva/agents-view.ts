/**
 * Regras de apresentação da tela "Agentes" (sem jargão técnico).
 * Funções puras, testáveis sem tela.
 */
export type AgentRow = {
  id: string;
  name: string;
  type: string;
  status: string;
};

export function agentFunctionLabel(type: string): string {
  return type === "prospecting" ? "Venda" : "Atendimento";
}

/** Agentes desativados por completo são aposentados e não aparecem na tela. */
export function isRetiredAgent(agent: Pick<AgentRow, "status">): boolean {
  return agent.status === "inactive";
}

export function visibleAgents<T extends Pick<AgentRow, "status">>(agents: readonly T[]): T[] {
  return agents.filter((agent) => !isRetiredAgent(agent));
}

export function isAgentOn(agent: Pick<AgentRow, "status">): boolean {
  return agent.status === "active";
}

export function agentStatusLabel(agent: Pick<AgentRow, "status">): string {
  return isAgentOn(agent) ? "Ligado" : "Desligado";
}

export function chipCountLabel(count: number): string {
  if (count === 0) return "Nenhum chip";
  return count === 1 ? "1 chip" : `${count} chips`;
}

export function shortText(text: string | null | undefined, max = 90): string {
  const clean = (text ?? "").replace(/\s+/g, " ").trim();
  if (!clean) return "Produto ainda não descrito";
  return clean.length > max ? `${clean.slice(0, max - 1).trimEnd()}…` : clean;
}
