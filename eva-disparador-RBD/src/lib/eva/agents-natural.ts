// Tela Agentes (flag eva.agentes_editor_natural): lista com os desligados, ligar/desligar pela
// Diretoria com registro e pedido de mudança do texto em linguagem natural (a IA só propõe).
import { supabase } from "@/integrations/supabase/client";
import { evaRpc } from "@/integrations/supabase/rpc";
import { rec, str } from "@/lib/eva/json-parse";

export const AGENTES_EDITOR_NATURAL_FLAG = "eva.agentes_editor_natural";
export const INSTRUCTION_MIN = 5;
export const INSTRUCTION_MAX = 1000;

/** Com a flag ligada a lista mostra todos os agentes, inclusive os desligados e os aposentados. */
export function agentsToShow<T extends { status: string }>(
  agents: readonly T[],
  showAll: boolean,
): T[] {
  return showAll ? [...agents] : agents.filter((agent) => agent.status !== "inactive");
}

/** Texto de confirmação do botão Ligar/Desligar. Deixa claro que a Fila de disparos não muda. */
export function powerConfirmText(type: string, turnOn: boolean): { title: string; body: string } {
  const sales = type === "prospecting";
  if (turnOn) {
    return {
      title: "Ligar este agente?",
      body: sales
        ? "Ligar NÃO dispara nada: a Fila de disparos continua pausada e só anda quando a Diretoria liberar as campanhas. O agente passa a poder trabalhar nelas depois disso."
        : "O agente volta a responder sozinho as conversas dos chips ligados a ele.",
    };
  }
  return {
    title: "Desligar este agente?",
    body: sales
      ? "O agente deixa de trabalhar nas campanhas. A Fila de disparos não muda por causa disso."
      : "O agente para de responder sozinho e as respostas automáticas pendentes são canceladas.",
  };
}

export function powerButtonLabel(on: boolean): string {
  return on ? "Desligar" : "Ligar";
}

const POWER_ERRORS: Record<string, string> = {
  agent_power_denied: "Só a Diretoria da empresa pode ligar ou desligar agentes.",
  agent_not_found: "Este agente não está mais disponível.",
  agent_power_disabled: "Ligar e desligar agentes ainda não está liberado para esta empresa.",
};
export function powerErrorText(error: unknown): string {
  const message = error instanceof Error ? error.message : (str(rec(error).message) ?? "");
  for (const [code, text] of Object.entries(POWER_ERRORS)) {
    if (message.includes(code)) return text;
  }
  return "Não foi possível concluir. Tente de novo.";
}

export async function setAgentPower(
  empresaId: string,
  agentId: string,
  turnOn: boolean,
): Promise<void> {
  const { error } = await evaRpc("eva_agent_set_power", {
    p_empresa: empresaId,
    p_agent: agentId,
    p_on: turnOn,
  });
  if (error) throw error;
}

export type PowerLast = { turnedOn: boolean; at: string | null; byName: string };

export async function fetchPowerLast(empresaId: string): Promise<Record<string, PowerLast>> {
  const { data, error } = await evaRpc("eva_agent_power_last", {
    p_empresa: empresaId,
  });
  if (error) throw error;
  const out: Record<string, PowerLast> = {};
  for (const item of Array.isArray(data) ? data : []) {
    const row = rec(item);
    const id = str(row.agent_id);
    if (!id) continue;
    out[id] = {
      turnedOn: row.turned_on === true,
      at: str(row.at),
      byName: str(row.by_name) ?? "Diretoria",
    };
  }
  return out;
}

export function powerLastLabel(last: PowerLast | undefined): string | null {
  if (!last?.at) return null;
  const date = new Date(last.at);
  if (Number.isNaN(date.getTime())) return null;
  const when = date.toLocaleString("pt-BR", {
    timeZone: "America/Sao_Paulo",
    dateStyle: "short",
    timeStyle: "short",
  });
  return `${last.turnedOn ? "Ligado" : "Desligado"} por ${last.byName} em ${when}`;
}

const REWRITE_ERRORS: Record<string, string> = {
  eva_c_level_required: "Só a Diretoria pode pedir mudanças no texto.",
  llm_not_configured: "A IA não está configurada neste ambiente.",
  llm_unavailable: "A IA não respondeu agora. Tente de novo.",
  llm_empty: "A IA não devolveu um texto válido. Tente de novo.",
};

/** Pede uma proposta de texto novo. Não grava nada: só devolve o texto para o ANTES x DEPOIS. */
export async function requestPromptRewrite(input: {
  empresaId: string;
  agentId: string;
  instruction: string;
  currentPrompt: string;
}): Promise<string> {
  const { data, error } = await supabase.functions.invoke("eva-agent-prompt-rewrite", {
    body: {
      empresa_id: input.empresaId,
      agent_id: input.agentId,
      instruction: input.instruction.trim(),
      current_prompt: input.currentPrompt,
    },
  });
  if (error) {
    const context = (error as { context?: Response }).context;
    const payload =
      context && typeof context.json === "function" ? await context.json().catch(() => null) : null;
    const code = str(rec(rec(payload).error).code) ?? "";
    throw new Error(REWRITE_ERRORS[code] ?? "Não foi possível pedir a mudança. Tente de novo.");
  }
  const proposal = str(rec(data).proposal);
  if (!proposal) throw new Error(REWRITE_ERRORS.llm_empty);
  return proposal;
}

export function canAskRewrite(instruction: string, busy: boolean): boolean {
  const size = instruction.trim().length;
  return !busy && size >= INSTRUCTION_MIN && size <= INSTRUCTION_MAX;
}
