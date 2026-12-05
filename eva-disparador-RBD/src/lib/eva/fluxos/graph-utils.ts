import type {
  FlowRegraKey,
  FluxoEdgeCondition,
  FluxoGraph,
  FluxoGraphEdge,
  FluxoGraphNode,
  FluxoNodeType,
  FluxoTrilho,
} from "./types";
import { vendedorParaEditor } from "./vendedor-motor";
import { FLUXO_NODE_TYPES } from "./types";

export type FluxoProblema = {
  nivel: "erro" | "aviso";
  mensagem: string;
  nodeId?: string;
};

const TIPOS = new Set<string>(FLUXO_NODE_TYPES);

export function isFluxoNodeType(value: unknown): value is FluxoNodeType {
  return typeof value === "string" && TIPOS.has(value);
}

/** Aceita o `graph` vindo do banco (jsonb) e garante a forma do contrato. */
export function normalizarGraph(raw: unknown): FluxoGraph {
  const obj = (raw ?? {}) as { nodes?: unknown; edges?: unknown };
  // Guarda o que o desenho carrega além de nós e ligações (settings.sai_quando, lanes, meta...).
  const {
    nodes: _n,
    edges: _e,
    trilhos: _t,
    ...extrasBrutos
  } = (raw && typeof raw === "object" && !Array.isArray(raw) ? raw : {}) as Record<string, unknown>;
  const extras = extrasBrutos;
  void _n;
  void _e;
  void _t;
  const nodes: FluxoGraphNode[] = [];
  if (Array.isArray(obj.nodes)) {
    for (const item of obj.nodes) {
      const n = item as Partial<FluxoGraphNode> & { position?: { x?: unknown; y?: unknown } };
      if (!n || typeof n.id !== "string" || !isFluxoNodeType(n.type)) continue;
      nodes.push({
        id: n.id,
        type: n.type,
        label: typeof n.label === "string" && n.label ? n.label : n.type,
        position: {
          x: Number(n.position?.x ?? 0) || 0,
          y: Number(n.position?.y ?? 0) || 0,
        },
        config: (n.type === "vendedor"
          ? vendedorParaEditor(
              (n.config && typeof n.config === "object" ? n.config : {}) as Record<string, unknown>,
            )
          : n.config && typeof n.config === "object"
            ? n.config
            : {}) as never,
        ...(Array.isArray(n.regras)
          ? { regras: n.regras.filter((r): r is FlowRegraKey => typeof r === "string") }
          : {}),
        ...(typeof n.trilho === "string" ? { trilho: n.trilho } : {}),
      });
    }
  }
  const ids = new Set(nodes.map((n) => n.id));
  const edges: FluxoGraphEdge[] = [];
  if (Array.isArray(obj.edges)) {
    for (const item of obj.edges) {
      const e = item as Partial<FluxoGraphEdge>;
      if (!e || typeof e.source !== "string" || typeof e.target !== "string") continue;
      if (!ids.has(e.source) || !ids.has(e.target)) continue;
      const condition: FluxoEdgeCondition | undefined =
        typeof e.condition === "string" && e.condition ? e.condition : undefined;
      edges.push({
        id: typeof e.id === "string" && e.id ? e.id : `${e.source}->${e.target}`,
        source: e.source,
        target: e.target,
        ...(condition ? { condition } : {}),
      });
    }
  }
  const trilhos: FluxoTrilho[] = [];
  const rawTrilhos = (obj as { trilhos?: unknown }).trilhos;
  if (Array.isArray(rawTrilhos)) {
    for (const item of rawTrilhos) {
      const t = item as Partial<FluxoTrilho>;
      if (!t || typeof t.key !== "string") continue;
      trilhos.push({
        key: t.key,
        label: typeof t.label === "string" ? t.label : t.key,
        x: Number(t.x ?? 0) || 0,
        width: Math.max(120, Number(t.width ?? 320) || 320),
      });
    }
  }
  const base = trilhos.length ? { nodes, edges, trilhos } : { nodes, edges };
  return { ...extras, ...base } as FluxoGraph;
}

/** Regras mínimas para um fluxo poder ser publicado. */
export function validarGraph(graph: FluxoGraph): FluxoProblema[] {
  const problemas: FluxoProblema[] = [];
  const gatilhos = graph.nodes.filter((n) => n.type === "gatilho");
  if (gatilhos.length === 0) {
    problemas.push({ nivel: "erro", mensagem: "O fluxo precisa de um gatilho para começar." });
  }
  if (gatilhos.length > 1) {
    problemas.push({ nivel: "erro", mensagem: "Use só um gatilho por fluxo." });
  }
  if (!graph.nodes.some((n) => n.type === "fim")) {
    problemas.push({ nivel: "aviso", mensagem: "O fluxo não tem um nó de fim." });
  }

  const saidas = new Map<string, FluxoGraphEdge[]>();
  const entradas = new Set<string>();
  for (const edge of graph.edges) {
    saidas.set(edge.source, [...(saidas.get(edge.source) ?? []), edge]);
    entradas.add(edge.target);
  }

  for (const node of graph.nodes) {
    const out = saidas.get(node.id) ?? [];
    if (node.type === "condicao") {
      const tem = new Set(out.map((e) => e.condition));
      if (!tem.has("sim") || !tem.has("nao")) {
        problemas.push({
          nivel: "erro",
          mensagem: `A condição "${node.label}" precisa das saídas sim e não.`,
          nodeId: node.id,
        });
      }
    } else if (node.type !== "fim" && out.length === 0) {
      problemas.push({
        nivel: "aviso",
        mensagem: `"${node.label}" não leva a lugar nenhum.`,
        nodeId: node.id,
      });
    }
    if (node.type !== "gatilho" && !entradas.has(node.id)) {
      problemas.push({
        nivel: "aviso",
        mensagem: `Nada chega em "${node.label}".`,
        nodeId: node.id,
      });
    }
    if (
      node.type === "agente" &&
      (node.config as { modo?: unknown }).modo !== "eva" &&
      !(node.config as { agent_id?: unknown }).agent_id
    ) {
      problemas.push({
        nivel: "aviso",
        mensagem: `"${node.label}" ainda não tem um agente escolhido.`,
        nodeId: node.id,
      });
    }
  }
  return problemas;
}

export function temErro(problemas: FluxoProblema[]) {
  return problemas.some((p) => p.nivel === "erro");
}

/** Conversão de A para B como percentual legível ("64%"). */
export function formatarConversao(valor: number | null | undefined) {
  if (valor === null || valor === undefined || Number.isNaN(valor)) return null;
  return `${Math.round(Math.max(0, Math.min(1, valor)) * 100)}%`;
}

export function graphsIguais(a: FluxoGraph, b: FluxoGraph) {
  return JSON.stringify(canonico(a)) === JSON.stringify(canonico(b));
}

function canonico(graph: FluxoGraph) {
  return {
    trilhos: graph.trilhos ?? [],
    nodes: [...graph.nodes]
      .sort((x, y) => x.id.localeCompare(y.id))
      .map((n) => ({
        id: n.id,
        type: n.type,
        label: n.label,
        position: { x: Math.round(n.position.x), y: Math.round(n.position.y) },
        config: n.config,
        regras: n.regras ?? [],
        trilho: n.trilho ?? null,
      })),
    edges: [...graph.edges]
      .sort((x, y) => x.id.localeCompare(y.id))
      .map((e) => ({ id: e.id, source: e.source, target: e.target, condition: e.condition })),
  };
}

export function removerNo(graph: FluxoGraph, nodeId: string): FluxoGraph {
  return {
    nodes: graph.nodes.filter((n) => n.id !== nodeId),
    edges: graph.edges.filter((e) => e.source !== nodeId && e.target !== nodeId),
  };
}

export function atualizarNo(
  graph: FluxoGraph,
  nodeId: string,
  patch: Partial<Pick<FluxoGraphNode, "label" | "config" | "position">>,
): FluxoGraph {
  return {
    ...graph,
    nodes: graph.nodes.map((n) =>
      n.id === nodeId
        ? ({
            ...n,
            ...patch,
            config: patch.config
              ? { ...(n.config as object), ...(patch.config as object) }
              : n.config,
          } as FluxoGraphNode)
        : n,
    ),
  };
}
