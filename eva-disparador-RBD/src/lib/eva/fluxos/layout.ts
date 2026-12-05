import type { FluxoDiff, FluxoGraph, FluxoGraphNode } from "./types";

const COLUNA = 300;
const LINHA = 170;
const X0 = 40;
const Y0 = 140;
/** Quantas etapas (colunas) cabem numa linha antes de o fluxo quebrar para a linha de baixo. */
export const COLUNAS_POR_LINHA = 4;
/** Espaço vertical extra entre uma linha de etapas e a seguinte. */
const FOLGA_ENTRE_LINHAS = 60;

/**
 * "Organizar automaticamente" (item 5): camadas da esquerda para a direita a partir do gatilho
 * (caminho mais longo), sem dependência externa. Nós soltos vão para o fim. Passando de
 * `colunasPorLinha` etapas, o fluxo quebra em linhas (como texto) em vez de virar uma tira
 * horizontal única; nesse caso as faixas coloridas (trilhos) deixam de fazer sentido e saem.
 */
export function organizarAutomaticamente(
  graph: FluxoGraph,
  colunasPorLinha: number = COLUNAS_POR_LINHA,
): FluxoGraph {
  const ids = graph.nodes.map((n) => n.id);
  const entradas = new Map<string, number>(ids.map((id) => [id, 0]));
  const saidas = new Map<string, string[]>(ids.map((id) => [id, []]));
  for (const e of graph.edges) {
    saidas.get(e.source)?.push(e.target);
    entradas.set(e.target, (entradas.get(e.target) ?? 0) + 1);
  }
  // Camada = caminho mais longo desde uma raiz (Kahn com ordem topológica; ciclos quebram no fim).
  const camada = new Map<string, number>();
  const fila = ids.filter((id) => (entradas.get(id) ?? 0) === 0);
  const restante = new Map(entradas);
  for (const id of fila) camada.set(id, 0);
  while (fila.length) {
    const atual = fila.shift()!;
    for (const prox of saidas.get(atual) ?? []) {
      camada.set(prox, Math.max(camada.get(prox) ?? 0, (camada.get(atual) ?? 0) + 1));
      restante.set(prox, (restante.get(prox) ?? 1) - 1);
      if (restante.get(prox) === 0) fila.push(prox);
    }
  }
  const maxCamada = Math.max(0, ...camada.values());
  for (const id of ids) if (!camada.has(id)) camada.set(id, maxCamada + 1);

  // Ordem dentro da camada: segue a ordem dos pais (sim antes de não) para cruzar menos setas.
  const ordem = new Map<string, number>(ids.map((id, i) => [id, i]));
  const porCamada = new Map<number, string[]>();
  for (const id of ids) {
    const c = camada.get(id)!;
    porCamada.set(c, [...(porCamada.get(c) ?? []), id]);
  }
  const posY = new Map<string, number>();
  const camadas = [...porCamada.keys()].sort((a, b) => a - b);
  for (const c of camadas) {
    const lista = porCamada.get(c)!;
    lista.sort((a, b) => {
      const pa = paiY(a),
        pb = paiY(b);
      return pa === pb ? ordem.get(a)! - ordem.get(b)! : pa - pb;
    });
    lista.forEach((id, i) => posY.set(id, i));
  }
  function paiY(id: string) {
    const pais = graph.edges.filter((e) => e.target === id);
    if (!pais.length) return 0;
    const ys = pais.map((e) => {
      const base = posY.get(e.source) ?? 0;
      return e.condition === "nao" ? base + 0.6 : e.condition === "sim" ? base - 0.1 : base;
    });
    return Math.min(...ys);
  }

  const porLinha = Math.max(1, Math.floor(colunasPorLinha));
  const quebra = camadas.length > porLinha;
  // Altura (em linhas de caixas) de cada faixa de etapas, para empilhar sem sobrepor.
  const alturaDaFaixa: number[] = [];
  if (quebra) {
    for (const c of camadas) {
      const faixa = Math.floor(c / porLinha);
      alturaDaFaixa[faixa] = Math.max(alturaDaFaixa[faixa] ?? 1, porCamada.get(c)!.length);
    }
  }
  const inicioDaFaixa: number[] = [];
  let acumulado = 0;
  alturaDaFaixa.forEach((linhas, faixa) => {
    inicioDaFaixa[faixa] = acumulado;
    acumulado += linhas * LINHA + FOLGA_ENTRE_LINHAS;
  });

  const nodes = graph.nodes.map((n) => {
    const c = camada.get(n.id) ?? 0;
    const linha = posY.get(n.id) ?? 0;
    return {
      ...n,
      position: quebra
        ? {
            x: X0 + (c % porLinha) * COLUNA,
            y: Y0 + (inicioDaFaixa[Math.floor(c / porLinha)] ?? 0) + linha * LINHA,
          }
        : { x: X0 + c * COLUNA, y: Y0 + linha * LINHA },
    };
  });
  if (quebra) {
    const semTrilhos = { ...graph, nodes };
    delete semTrilhos.trilhos;
    return semTrilhos;
  }
  return { ...graph, nodes, trilhos: recalcularTrilhos(graph, nodes) };
}

/** Realinha os trilhos aos nós que moram neles depois do auto-layout. */
function recalcularTrilhos(graph: FluxoGraph, nodes: FluxoGraphNode[]) {
  if (!graph.trilhos?.length) return graph.trilhos;
  return graph.trilhos.map((t) => {
    const xs = nodes.filter((n) => n.trilho === t.key).map((n) => n.position.x);
    if (!xs.length) return t;
    const x = Math.min(...xs) - 20;
    return { ...t, x, width: Math.max(...xs) + 260 - x + 40 };
  });
}

/** O que mudou entre duas versões (item 15). */
export function compararGraphs(antes: FluxoGraph, depois: FluxoGraph): FluxoDiff {
  const a = new Map(antes.nodes.map((n) => [n.id, n]));
  const d = new Map(depois.nodes.map((n) => [n.id, n]));
  const semPosicao = (n: FluxoGraphNode) =>
    JSON.stringify({ label: n.label, config: n.config, regras: n.regras ?? [] });
  const ea = new Map(antes.edges.map((e) => [`${e.source}>${e.target}:${e.condition ?? ""}`, e]));
  const ed = new Map(depois.edges.map((e) => [`${e.source}>${e.target}:${e.condition ?? ""}`, e]));
  return {
    nos_adicionados: depois.nodes.filter((n) => !a.has(n.id)),
    nos_removidos: antes.nodes.filter((n) => !d.has(n.id)),
    nos_alterados: depois.nodes
      .filter((n) => a.has(n.id) && semPosicao(a.get(n.id)!) !== semPosicao(n))
      .map((n) => ({ antes: a.get(n.id)!, depois: n })),
    ligacoes_adicionadas: [...ed.entries()].filter(([k]) => !ea.has(k)).map(([, e]) => e),
    ligacoes_removidas: [...ea.entries()].filter(([k]) => !ed.has(k)).map(([, e]) => e),
  };
}

/** Ordem de leitura do Flow para a lista do celular (item 20): do gatilho em diante. */
export function ordemDeLeitura(graph: FluxoGraph): FluxoGraphNode[] {
  const porId = new Map(graph.nodes.map((n) => [n.id, n]));
  const vistos = new Set<string>();
  const resultado: FluxoGraphNode[] = [];
  const visitar = (id: string) => {
    if (vistos.has(id)) return;
    const node = porId.get(id);
    if (!node) return;
    vistos.add(id);
    resultado.push(node);
    const saidas = graph.edges
      .filter((e) => e.source === id)
      .sort((x, y) => (x.condition === "nao" ? 1 : 0) - (y.condition === "nao" ? 1 : 0));
    for (const e of saidas) visitar(e.target);
  };
  for (const n of graph.nodes.filter((n) => n.type === "gatilho")) visitar(n.id);
  for (const n of graph.nodes) visitar(n.id);
  return resultado;
}

/**
 * Mapa de calor (item 4): onde mais gente trava. Devolve 0 (nada), 1 (morno), 2 (quente) por nó,
 * a partir de "travados" vindos da W4 ou, sem isso, dos leads parados em nós que não são fim.
 */
export function calorPorNo(
  graph: FluxoGraph,
  nodes: Record<string, { leads: number; travados?: number }>,
): Record<string, 0 | 1 | 2> {
  const valores = graph.nodes
    .filter((n) => n.type !== "fim" && n.type !== "gatilho")
    .map((n) => [n.id, nodes[n.id]?.travados ?? nodes[n.id]?.leads ?? 0] as const);
  const max = Math.max(0, ...valores.map(([, v]) => v));
  const calor: Record<string, 0 | 1 | 2> = {};
  if (max < 3) return calor;
  for (const [id, v] of valores) {
    if (v === max) calor[id] = 2;
    else if (v >= max * 0.6) calor[id] = 1;
  }
  return calor;
}
