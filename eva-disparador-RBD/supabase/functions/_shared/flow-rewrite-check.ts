// Conferência da proposta de alteração do Flow feita pela IA (edge eva-flow-rewrite).
// Código puro, sem Deno nem rede, para testar no vitest. A tela confere de novo antes de mostrar.

export const FLOW_NODE_TYPES = [
  "gatilho",
  "agente",
  "mensagem",
  "espera",
  "condicao",
  "intencao",
  "etapa_crm",
  "financeiro",
  "humano",
  "vendedor",
  "fim",
] as const;

export type FlowRewriteGraph = {
  nodes: {
    id: string;
    type: string;
    label: string;
    position: { x: number; y: number };
    config: Record<string, unknown>;
    [key: string]: unknown;
  }[];
  edges: { id: string; source: string; target: string; condition?: string }[];
  [key: string]: unknown;
};

export type FlowRewriteCheck =
  | { ok: true; graph: FlowRewriteGraph }
  | { ok: false; code: string; message: string };

const MAX_NODES = 60;
const MAX_EDGES = 150;
const ID = /^[A-Za-z0-9_-]{1,60}$/;

const rec = (v: unknown): Record<string, unknown> =>
  v && typeof v === "object" && !Array.isArray(v) ? (v as Record<string, unknown>) : {};

const refuse = (code: string, message: string): FlowRewriteCheck => ({ ok: false, code, message });

function envioWhatsapp(config: Record<string, unknown>) {
  return config.canal === undefined || config.canal === "whatsapp";
}

/**
 * Recusa a proposta que:
 * - usa caixa que não existe (tipo fora do catálogo) ou seta para caixa que não existe;
 * - tem mensagem de WhatsApp sem a trava "só para número com WhatsApp validado";
 * - tira o SAIR de uma mensagem que já tinha.
 */
export function checkFlowProposal(raw: unknown, atual: FlowRewriteGraph): FlowRewriteCheck {
  const g = rec(raw);
  const nodes = g.nodes;
  const edges = g.edges;
  if (!Array.isArray(nodes) || !Array.isArray(edges)) {
    return refuse("proposal_invalid", "A proposta não veio no formato do Flow.");
  }
  if (nodes.length < 1 || nodes.length > MAX_NODES || edges.length > MAX_EDGES) {
    return refuse("proposal_too_big", "A proposta tem caixas ou setas demais.");
  }
  const antes = new Map(atual.nodes.map((n) => [n.id, n]));
  const ids = new Set<string>();
  const saida: FlowRewriteGraph["nodes"] = [];
  for (const item of nodes) {
    const n = rec(item);
    const id = typeof n.id === "string" ? n.id : "";
    if (!ID.test(id) || ids.has(id)) {
      return refuse(
        "proposal_node_id",
        "Uma caixa da proposta tem identificador inválido ou repetido.",
      );
    }
    ids.add(id);
    const type = typeof n.type === "string" ? n.type : "";
    if (!(FLOW_NODE_TYPES as readonly string[]).includes(type)) {
      return refuse(
        "proposal_node_type",
        `A proposta usa uma caixa que não existe: "${type || "?"}".`,
      );
    }
    const label = typeof n.label === "string" ? n.label.trim() : "";
    if (!label || label.length > 120) {
      return refuse(
        "proposal_node_label",
        "Uma caixa da proposta ficou sem nome (ou com nome longo demais).",
      );
    }
    const config = rec(n.config);
    const anterior = antes.get(id);
    const posicao = rec(n.position);
    const position =
      typeof posicao.x === "number" && typeof posicao.y === "number"
        ? { x: posicao.x, y: posicao.y }
        : (anterior?.position ?? { x: 0, y: 0 });
    if (type === "mensagem" && envioWhatsapp(config)) {
      if (config.exige_whatsapp_validado !== true) {
        return refuse(
          "proposal_unvalidated_number",
          `A mensagem "${label}" não pode sair para número sem WhatsApp validado.`,
        );
      }
      const textoAntes = String(rec(anterior?.config).texto ?? "");
      const textoDepois = String(config.texto ?? "");
      if (/\bSAIR\b/.test(textoAntes) && !/\bSAIR\b/.test(textoDepois)) {
        return refuse(
          "proposal_sair_removed",
          `A mensagem "${label}" perdeu o aviso para responder SAIR.`,
        );
      }
    }
    saida.push({ ...n, id, type, label, position, config });
  }
  if (saida.filter((n) => n.type === "gatilho").length !== 1) {
    return refuse("proposal_trigger", "O Flow precisa ter exatamente um gatilho.");
  }
  const edgeIds = new Set<string>();
  const setas: FlowRewriteGraph["edges"] = [];
  for (const item of edges) {
    const e = rec(item);
    const id = typeof e.id === "string" ? e.id : "";
    const source = typeof e.source === "string" ? e.source : "";
    const target = typeof e.target === "string" ? e.target : "";
    if (!ID.test(id) || edgeIds.has(id)) {
      return refuse(
        "proposal_edge_id",
        "Uma seta da proposta tem identificador inválido ou repetido.",
      );
    }
    edgeIds.add(id);
    if (!ids.has(source) || !ids.has(target)) {
      return refuse(
        "proposal_edge_missing_node",
        "Uma seta da proposta aponta para uma caixa que não existe.",
      );
    }
    const condition = typeof e.condition === "string" ? e.condition : undefined;
    setas.push(condition ? { id, source, target, condition } : { id, source, target });
  }
  const { nodes: _n, edges: _e, ...extras } = g;
  void _n;
  void _e;
  return { ok: true, graph: { ...atual, ...extras, nodes: saida, edges: setas } };
}
