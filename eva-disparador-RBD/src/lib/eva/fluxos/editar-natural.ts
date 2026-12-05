// Editar o Flow falando (flag eva.flow_editar_natural). A IA só PROPÕE; nada daqui grava ou publica.
// A tela confere a proposta com o mesmo validador do editor antes de mostrar ANTES x DEPOIS.
import { supabase } from "@/integrations/supabase/client";
import { normalizarGraph } from "./graph-utils";
import { compararGraphs } from "./layout";
import { validarNo } from "./validacao";
import { FLUXO_NODE_TYPES, type FluxoDiff, type FluxoGraph } from "./types";
import type { TipoNo } from "./tipos-no";

export const FLOW_EDITAR_NATURAL_FLAG = "eva.flow_editar_natural";
export const PEDIDO_MIN = 5;
export const PEDIDO_MAX = 1000;

const ERROS_DO_SERVIDOR: Record<string, string> = {
  eva_c_level_required: "Só a Diretoria pode pedir mudanças no Flow.",
  llm_not_configured: "A IA não está configurada neste ambiente.",
  llm_unavailable: "A IA não respondeu agora. Tente de novo.",
  llm_empty: "A IA não devolveu uma proposta válida. Tente de novo.",
};

export type PropostaConferida =
  | { ok: true; graph: FluxoGraph; diff: FluxoDiff }
  | { ok: false; motivos: string[] };

const eWhatsapp = (config: Record<string, unknown>) =>
  config.canal === undefined || config.canal === "whatsapp";

/**
 * Confere a proposta da IA contra o Flow atual. Recusa caixa inexistente, seta solta, mensagem de
 * WhatsApp sem a trava de número validado, SAIR removido e qualquer erro do validador do editor.
 */
export function conferirProposta(atual: FluxoGraph, bruta: unknown): PropostaConferida {
  const motivos: string[] = [];
  const tipos = new Set<string>(FLUXO_NODE_TYPES);
  const crua = (bruta ?? {}) as { nodes?: unknown; edges?: unknown };
  const nodesCrus = Array.isArray(crua.nodes) ? (crua.nodes as Record<string, unknown>[]) : [];
  const edgesCrus = Array.isArray(crua.edges) ? (crua.edges as Record<string, unknown>[]) : [];
  if (!nodesCrus.length) return { ok: false, motivos: ["A proposta veio sem caixas."] };
  for (const n of nodesCrus) {
    if (typeof n.type !== "string" || !tipos.has(n.type)) {
      motivos.push(`A proposta usa uma caixa que não existe: "${String(n.type ?? "?")}".`);
    }
  }
  if (motivos.length) return { ok: false, motivos };
  const ids = new Set(nodesCrus.map((n) => String(n.id)));
  for (const e of edgesCrus) {
    if (!ids.has(String(e.source)) || !ids.has(String(e.target))) {
      motivos.push("Uma seta da proposta aponta para uma caixa que não existe.");
      break;
    }
  }
  if (motivos.length) return { ok: false, motivos };

  const proposta = normalizarGraph({ ...atual, nodes: nodesCrus, edges: edgesCrus });
  const antes = new Map(atual.nodes.map((n) => [n.id, n]));
  for (const no of proposta.nodes) {
    const config = no.config as Record<string, unknown>;
    if (no.type === "mensagem" && eWhatsapp(config)) {
      if (config.exige_whatsapp_validado !== true) {
        motivos.push(`A mensagem "${no.label}" não pode sair para número sem WhatsApp validado.`);
      }
      const textoAntes = String((antes.get(no.id)?.config as Record<string, unknown>)?.texto ?? "");
      if (/\bSAIR\b/.test(textoAntes) && !/\bSAIR\b/.test(String(config.texto ?? ""))) {
        motivos.push(`A mensagem "${no.label}" perdeu o aviso para responder SAIR.`);
      }
    }
    const erros = validarNo(no.type as TipoNo, config);
    for (const msg of Object.values(erros)) motivos.push(`"${no.label}": ${msg}`);
  }
  if (proposta.nodes.filter((n) => n.type === "gatilho").length !== 1) {
    motivos.push("O Flow precisa ter exatamente um gatilho.");
  }
  if (motivos.length) return { ok: false, motivos };
  return { ok: true, graph: proposta, diff: compararGraphs(atual, proposta) };
}

export type PedirMudanca = (input: {
  empresaId: string;
  flowId: string;
  instruction: string;
  graph: FluxoGraph;
}) => Promise<unknown>;

/** Chama a edge eva-flow-rewrite. Não grava nada: devolve só a proposta bruta. */
export const pedirMudancaNaEdge: PedirMudanca = async (input) => {
  const { data, error } = await supabase.functions.invoke("eva-flow-rewrite", {
    body: {
      empresa_id: input.empresaId,
      flow_id: input.flowId,
      instruction: input.instruction.trim(),
      graph: { nodes: input.graph.nodes, edges: input.graph.edges },
    },
  });
  if (error) {
    const context = (error as { context?: Response }).context;
    const payload =
      context && typeof context.json === "function" ? await context.json().catch(() => null) : null;
    const erro = (payload as { error?: { code?: string; message?: string } } | null)?.error;
    throw new Error(
      ERROS_DO_SERVIDOR[erro?.code ?? ""] ??
        (erro?.code?.startsWith("proposal_") ? erro.message : undefined) ??
        "Não foi possível pedir a mudança. Tente de novo.",
    );
  }
  const proposta = (data as { proposal?: unknown } | null)?.proposal;
  if (!proposta) throw new Error(ERROS_DO_SERVIDOR.llm_empty);
  return proposta;
};

export function podePedir(instrucao: string, ocupado: boolean) {
  const tamanho = instrucao.trim().length;
  return !ocupado && tamanho >= PEDIDO_MIN && tamanho <= PEDIDO_MAX;
}
