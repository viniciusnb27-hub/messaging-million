// A small, dependency-free renderer for the subset of Mermaid flowcharts the
// EVA manual uses. It turns the text of a ```mermaid block into positioned
// nodes and edges; the page draws them as inline SVG. Nothing is fetched and
// nothing runs outside the browser tab, so the manual works offline, prints
// the same way it shows and never sends content to a diagram service.
//
// Supported: `flowchart`/`graph` with TD, TB, LR (BT/RL fall back to TD/LR),
// node shapes [ ], ( ), ([ ]), [( )], (( )), { }, edges -->, ---, -.->, ==>,
// labels as `-- texto -->` or `-->|texto|`, chains `A --> B --> C` and `&`.
// Anything else (subgraph, style, classDef, click, comments) is ignored.

export type FlowDirection = "TD" | "LR";
export type FlowShape = "box" | "round" | "stadium" | "database" | "circle" | "decision";
export type FlowEdgeStyle = "solid" | "dotted" | "thick" | "line";
export type FlowRole = "start" | "end" | "step";

export type FlowNode = {
  id: string;
  label: string;
  lines: string[];
  shape: FlowShape;
  role: FlowRole;
  rank: number;
  x: number;
  y: number;
  width: number;
  height: number;
};

export type FlowEdge = {
  from: string;
  to: string;
  label: string;
  style: FlowEdgeStyle;
  path: string;
  labelX: number;
  labelY: number;
};

export type FlowChart = {
  direction: FlowDirection;
  width: number;
  height: number;
  nodes: FlowNode[];
  edges: FlowEdge[];
};

type ParsedNode = { id: string; label: string; shape: FlowShape };
type ParsedEdge = { from: string; to: string; label: string; style: FlowEdgeStyle };

const SHAPES: Array<{ open: string; close: string; shape: FlowShape }> = [
  { open: "([", close: "])", shape: "stadium" },
  { open: "[(", close: ")]", shape: "database" },
  { open: "((", close: "))", shape: "circle" },
  { open: "{{", close: "}}", shape: "decision" },
  { open: "[", close: "]", shape: "box" },
  { open: "(", close: ")", shape: "round" },
  { open: "{", close: "}", shape: "decision" },
];

const IGNORED_LINE =
  /^(subgraph\b|end\b|style\b|classDef\b|class\b|click\b|linkStyle\b|direction\b|%%)/;

function cleanLabel(raw: string) {
  let text = raw.trim();
  if (text.startsWith('"') && text.endsWith('"') && text.length >= 2) text = text.slice(1, -1);
  return text
    .replace(/<br\s*\/?>/gi, "\n")
    .replace(/#quot;/g, '"')
    .replace(/\s+\n/g, "\n")
    .trim();
}

/** Reads `A`, `A[texto]`, `A{texto}`… at the start of `source`. */
function readNode(source: string): { node: ParsedNode; rest: string } | null {
  const idMatch = /^\s*([A-Za-z0-9_À-ÿ]+)/.exec(source);
  if (!idMatch) return null;
  const id = idMatch[1];
  let rest = source.slice(idMatch[0].length);
  for (const { open, close, shape } of SHAPES) {
    if (!rest.startsWith(open)) continue;
    const end = findClose(rest, open.length, close);
    if (end < 0) continue;
    const label = cleanLabel(rest.slice(open.length, end));
    rest = rest.slice(end + close.length);
    return { node: { id, label, shape }, rest };
  }
  return { node: { id, label: "", shape: "box" }, rest };
}

/** Finds the closing delimiter, skipping quoted text so `["a ) b"]` works. */
function findClose(text: string, from: number, close: string) {
  let quoted = false;
  for (let index = from; index < text.length; index += 1) {
    if (text[index] === '"') quoted = !quoted;
    if (!quoted && text.startsWith(close, index)) return index;
  }
  return -1;
}

const EDGE =
  /^\s*(?:(--|==|-\.)\s*([^-=>|][^>]*?)\s*(-->|==>|\.->|---)|(-->|==>|-\.->|-\.-|---|--o|--x))\s*(?:\|([^|]*)\|)?/;

function readEdge(source: string): { label: string; style: FlowEdgeStyle; rest: string } | null {
  const match = EDGE.exec(source);
  if (!match) return null;
  const arrow = match[3] ?? match[4] ?? "-->";
  const style: FlowEdgeStyle =
    arrow.includes(".") || match[1] === "-."
      ? "dotted"
      : arrow.startsWith("==") || match[1] === "=="
        ? "thick"
        : arrow === "---" || arrow === "-.-"
          ? "line"
          : "solid";
  const label = cleanLabel(match[2] ?? match[5] ?? "");
  return { label, style, rest: source.slice(match[0].length) };
}

/** Reads `A & B` groups. */
function readGroup(source: string): { nodes: ParsedNode[]; rest: string } | null {
  const first = readNode(source);
  if (!first) return null;
  const nodes = [first.node];
  let rest = first.rest;
  for (;;) {
    const amp = /^\s*&\s*/.exec(rest);
    if (!amp) break;
    const next = readNode(rest.slice(amp[0].length));
    if (!next) break;
    nodes.push(next.node);
    rest = next.rest;
  }
  return { nodes, rest };
}

export function parseFlowchart(source: string): {
  direction: FlowDirection;
  nodes: ParsedNode[];
  edges: ParsedEdge[];
} | null {
  const lines = source
    .split(/\r?\n/)
    .flatMap((line) => line.split(";"))
    .map((line) => line.trim())
    .filter(Boolean);
  const header = /^(flowchart|graph)\s+(TD|TB|BT|LR|RL)\b/i.exec(lines[0] ?? "");
  if (!header) return null;
  const axis = header[2].toUpperCase();
  const direction: FlowDirection = axis === "LR" || axis === "RL" ? "LR" : "TD";

  const nodes = new Map<string, ParsedNode>();
  const edges: ParsedEdge[] = [];
  const remember = (node: ParsedNode) => {
    const known = nodes.get(node.id);
    if (!known) nodes.set(node.id, node);
    else if (node.label && !known.label) nodes.set(node.id, node);
  };

  for (const line of lines.slice(1)) {
    if (IGNORED_LINE.test(line)) continue;
    let group = readGroup(line);
    if (!group) continue;
    group.nodes.forEach(remember);
    let rest = group.rest;
    for (;;) {
      const edge = readEdge(rest);
      if (!edge) break;
      const next = readGroup(edge.rest);
      if (!next) break;
      next.nodes.forEach(remember);
      for (const from of group.nodes) {
        for (const to of next.nodes) {
          edges.push({ from: from.id, to: to.id, label: edge.label, style: edge.style });
        }
      }
      group = next;
      rest = next.rest;
    }
  }
  if (!nodes.size) return null;
  return {
    direction,
    nodes: [...nodes.values()].map((node) => ({ ...node, label: node.label || node.id })),
    edges,
  };
}

const CHAR_WIDTH = 6.6;
const LINE_HEIGHT = 16;
const MAX_CHARS = 24;

export function wrapLabel(label: string, maxChars = MAX_CHARS): string[] {
  const out: string[] = [];
  for (const paragraph of label.split("\n")) {
    let line = "";
    for (const word of paragraph.split(/\s+/).filter(Boolean)) {
      if (!line) line = word;
      else if (line.length + 1 + word.length <= maxChars) line += ` ${word}`;
      else {
        out.push(line);
        line = word;
      }
    }
    if (line) out.push(line);
  }
  return out.length ? out : [""];
}

function sizeOf(lines: string[], shape: FlowShape) {
  const longest = Math.max(...lines.map((line) => line.length), 4);
  let width = Math.round(longest * CHAR_WIDTH + 28);
  let height = lines.length * LINE_HEIGHT + 20;
  if (shape === "decision") {
    width = Math.round(width * 1.35);
    height = Math.round(height * 1.5);
  }
  if (shape === "circle") {
    const side = Math.max(width, height);
    width = side;
    height = side;
  }
  if (shape === "database") height += 10;
  return { width: Math.max(width, 72), height };
}

/** Ranks by longest path from the roots, ignoring edges that close a cycle. */
function assignRanks(ids: string[], edges: ParsedEdge[]) {
  const outgoing = new Map(ids.map((id) => [id, [] as string[]]));
  for (const edge of edges) outgoing.get(edge.from)?.push(edge.to);
  const state = new Map<string, 0 | 1 | 2>();
  const backEdges = new Set<string>();
  const visit = (id: string) => {
    state.set(id, 1);
    for (const next of outgoing.get(id) ?? []) {
      const seen = state.get(next) ?? 0;
      if (seen === 1) backEdges.add(`${id}->${next}`);
      else if (seen === 0) visit(next);
    }
    state.set(id, 2);
  };
  const incomingCount = new Map(ids.map((id) => [id, 0]));
  for (const edge of edges) incomingCount.set(edge.to, (incomingCount.get(edge.to) ?? 0) + 1);
  for (const id of ids) if (!incomingCount.get(id)) visit(id);
  for (const id of ids) if (!state.get(id)) visit(id);

  const forward = edges.filter(
    (edge) => edge.from !== edge.to && !backEdges.has(`${edge.from}->${edge.to}`),
  );
  const rank = new Map(ids.map((id) => [id, 0]));
  // Bellman-style relaxation on a DAG: at most ids.length passes.
  for (let pass = 0; pass < ids.length; pass += 1) {
    let changed = false;
    for (const edge of forward) {
      const candidate = (rank.get(edge.from) ?? 0) + 1;
      if (candidate > (rank.get(edge.to) ?? 0)) {
        rank.set(edge.to, candidate);
        changed = true;
      }
    }
    if (!changed) break;
  }
  return { rank, forward };
}

const RANK_GAP = 64;
const NODE_GAP = 28;
const MARGIN = 16;

export function layoutFlowchart(source: string): FlowChart | null {
  const parsed = parseFlowchart(source);
  if (!parsed) return null;
  const { direction } = parsed;
  const ids = parsed.nodes.map((node) => node.id);
  const { rank, forward } = assignRanks(ids, parsed.edges);

  const hasIncoming = new Set(parsed.edges.map((edge) => edge.to));
  const hasOutgoing = new Set(parsed.edges.map((edge) => edge.from));
  const nodes = new Map<string, FlowNode>(
    parsed.nodes.map((node) => {
      const lines = wrapLabel(node.label);
      const size = sizeOf(lines, node.shape);
      const role: FlowRole = !hasIncoming.has(node.id)
        ? "start"
        : !hasOutgoing.has(node.id)
          ? "end"
          : "step";
      return [node.id, { ...node, lines, role, rank: rank.get(node.id) ?? 0, x: 0, y: 0, ...size }];
    }),
  );

  // Order inside each rank: first appearance, then barycenter sweeps.
  const maxRank = Math.max(...[...nodes.values()].map((node) => node.rank));
  const layers: string[][] = Array.from({ length: maxRank + 1 }, () => []);
  for (const id of ids) layers[nodes.get(id)!.rank].push(id);
  const position = new Map<string, number>();
  const refresh = () => layers.forEach((layer) => layer.forEach((id, i) => position.set(id, i)));
  refresh();
  const parents = new Map(ids.map((id) => [id, [] as string[]]));
  const children = new Map(ids.map((id) => [id, [] as string[]]));
  for (const edge of forward) {
    parents.get(edge.to)?.push(edge.from);
    children.get(edge.from)?.push(edge.to);
  }
  const sweep = (layer: string[], neighbours: Map<string, string[]>) => {
    const score = new Map(
      layer.map((id) => {
        const near = neighbours.get(id) ?? [];
        const value = near.length
          ? near.reduce((sum, other) => sum + (position.get(other) ?? 0), 0) / near.length
          : (position.get(id) ?? 0);
        return [id, value];
      }),
    );
    layer.sort((a, b) => score.get(a)! - score.get(b)! || ids.indexOf(a) - ids.indexOf(b));
  };
  for (let round = 0; round < 4; round += 1) {
    for (let r = 1; r < layers.length; r += 1) sweep(layers[r], parents);
    refresh();
    for (let r = layers.length - 2; r >= 0; r -= 1) sweep(layers[r], children);
    refresh();
  }

  // Coordinates. "Main" axis = across ranks; "cross" axis = inside a rank.
  const horizontal = direction === "LR";
  const mainSize = (node: FlowNode) => (horizontal ? node.width : node.height);
  const crossSize = (node: FlowNode) => (horizontal ? node.height : node.width);
  const layerCross = layers.map((layer) =>
    layer.reduce((sum, id, index) => sum + crossSize(nodes.get(id)!) + (index ? NODE_GAP : 0), 0),
  );
  const totalCross = Math.max(...layerCross);
  let main = MARGIN;
  layers.forEach((layer, r) => {
    const thickness = Math.max(...layer.map((id) => mainSize(nodes.get(id)!)));
    let cross = MARGIN + (totalCross - layerCross[r]) / 2;
    for (const id of layer) {
      const node = nodes.get(id)!;
      const centerMain = main + thickness / 2;
      const centerCross = cross + crossSize(node) / 2;
      node.x = horizontal ? centerMain : centerCross;
      node.y = horizontal ? centerCross : centerMain;
      cross += crossSize(node) + NODE_GAP;
    }
    main += thickness + RANK_GAP;
  });
  const mainTotal = main - RANK_GAP + MARGIN;
  const crossTotal = totalCross + MARGIN * 2;
  const width = Math.ceil(horizontal ? mainTotal : crossTotal);
  const height = Math.ceil(horizontal ? crossTotal : mainTotal);

  const edges: FlowEdge[] = parsed.edges.map((edge) => {
    const a = nodes.get(edge.from)!;
    const b = nodes.get(edge.to)!;
    return { ...edge, ...routeEdge(a, b, horizontal, width, height) };
  });

  return { direction, width, height, nodes: [...nodes.values()], edges };
}

function cubicPoint(
  x0: number,
  y0: number,
  x1: number,
  y1: number,
  x2: number,
  y2: number,
  x3: number,
  y3: number,
  t: number,
) {
  const u = 1 - t;
  const w = [u * u * u, 3 * u * u * t, 3 * u * t * t, t * t * t];
  return {
    x: w[0] * x0 + w[1] * x1 + w[2] * x2 + w[3] * x3,
    y: w[0] * y0 + w[1] * y1 + w[2] * y2 + w[3] * y3,
  };
}

function routeEdge(a: FlowNode, b: FlowNode, horizontal: boolean, width: number, height: number) {
  const round = (value: number) => Math.round(value * 10) / 10;
  if (a.id === b.id) {
    const x = a.x + a.width / 2;
    const path = `M ${round(x)} ${round(a.y - 8)} C ${round(x + 36)} ${round(a.y - 24)}, ${round(
      x + 36,
    )} ${round(a.y + 24)}, ${round(x)} ${round(a.y + 8)}`;
    return { path, labelX: round(x + 30), labelY: round(a.y) };
  }
  const forward = b.rank > a.rank;
  if (horizontal) {
    if (forward) {
      const sx = a.x + a.width / 2;
      const tx = b.x - b.width / 2;
      const mid = (sx + tx) / 2;
      const path = `M ${round(sx)} ${round(a.y)} C ${round(mid)} ${round(a.y)}, ${round(mid)} ${round(
        b.y,
      )}, ${round(tx)} ${round(b.y)}`;
      const label = cubicPoint(sx, a.y, mid, a.y, mid, b.y, tx, b.y, 0.6);
      return { path, labelX: round(label.x), labelY: round(label.y) };
    }
    // Back or same-rank edge: loop below both nodes.
    const below = Math.min(height - 4, Math.max(a.y + a.height / 2, b.y + b.height / 2) + 26);
    const path = `M ${round(a.x)} ${round(a.y + a.height / 2)} C ${round(a.x)} ${round(below)}, ${round(
      b.x,
    )} ${round(below)}, ${round(b.x)} ${round(b.y + b.height / 2)}`;
    return { path, labelX: round((a.x + b.x) / 2), labelY: round(below - 6) };
  }
  if (forward) {
    const sy = a.y + a.height / 2;
    const ty = b.y - b.height / 2;
    const mid = (sy + ty) / 2;
    const path = `M ${round(a.x)} ${round(sy)} C ${round(a.x)} ${round(mid)}, ${round(b.x)} ${round(
      mid,
    )}, ${round(b.x)} ${round(ty)}`;
    // Label on the curve, past the middle: edges leaving the same decision
    // fan out before their labels, so the labels do not sit on each other.
    const label = cubicPoint(a.x, sy, a.x, mid, b.x, mid, b.x, ty, 0.68);
    return { path, labelX: round(label.x), labelY: round(label.y) };
  }
  // Back or same-rank edge: loop out of the right side.
  const side = Math.min(width - 4, Math.max(a.x + a.width / 2, b.x + b.width / 2) + 30);
  const path = `M ${round(a.x + a.width / 2)} ${round(a.y)} C ${round(side)} ${round(a.y)}, ${round(
    side,
  )} ${round(b.y)}, ${round(b.x + b.width / 2)} ${round(b.y)}`;
  return { path, labelX: round(side - 4), labelY: round((a.y + b.y) / 2) };
}
