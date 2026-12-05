/**
 * Renderizador de placeholders do construtor de documentos, compatível com o
 * subconjunto de Handlebars usado nos modelos de `templates/contracts/`.
 *
 * Roda no navegador e no Node sem dependências (o `render.ts` usa Handlebars e
 * `node:crypto`, que não entram no bundle web). Os testes garantem que o
 * resultado é o mesmo do Handlebars em modo estrito.
 *
 * Sintaxe aceita:
 *   {{caminho.do.valor}}                    valor com escape HTML
 *   {{#if caminho}} ... {{else}} ... {{/if}} condicional (falso, vazio, 0, [] vão para o else)
 *   {{#unless caminho}} ... {{/unless}}
 *   {{#each lista}} {{campo}} {{/each}}     repetição; dentro do bloco o contexto é o item
 *   {{!-- comentário --}}
 *
 * Modo estrito: caminho inexistente lança erro, para que um modelo nunca saia
 * com campo em branco por erro de digitação. `{{{triplo}}}` (HTML sem escape)
 * não é aceito.
 */

type TemplateNode =
  | { type: "text"; value: string }
  | { type: "value"; path: string }
  | { type: "if"; path: string; negate: boolean; then: TemplateNode[]; otherwise: TemplateNode[] }
  | { type: "each"; path: string; body: TemplateNode[] };

const TOKEN = /\{\{(\{?)\s*([\s\S]*?)\s*(\}?)\}\}/g;
const PATH = /^(this|[A-Za-z_$][\w$]*)(\.[A-Za-z_$][\w$]*)*$/;

export class TemplateRenderError extends Error {
  constructor(message: string) {
    super(message);
    this.name = "TemplateRenderError";
  }
}

function assertPath(path: string): string {
  if (!PATH.test(path)) throw new TemplateRenderError(`Placeholder inválido: {{${path}}}.`);
  return path;
}

interface ParseFrame {
  kind: "root" | "if" | "unless" | "each";
  nodes: TemplateNode[];
  node?: Extract<TemplateNode, { type: "if" } | { type: "each" }>;
  inElse: boolean;
}

function parse(template: string): TemplateNode[] {
  const root: ParseFrame = { kind: "root", nodes: [], inElse: false };
  const stack: ParseFrame[] = [root];
  let cursor = 0;

  const current = () => stack[stack.length - 1];
  const push = (node: TemplateNode) => current().nodes.push(node);

  for (const match of template.matchAll(TOKEN)) {
    const [raw, openTriple, body = "", closeTriple] = match;
    const index = match.index;
    if (index > cursor) push({ type: "text", value: template.slice(cursor, index) });
    cursor = index + raw.length;

    if (body.startsWith("!")) continue;
    if (openTriple || closeTriple) {
      throw new TemplateRenderError(`HTML sem escape não é permitido: ${raw}.`);
    }

    if (body.startsWith("#")) {
      const [helper = "", argument = "", ...rest] = body.slice(1).trim().split(/\s+/);
      if (rest.length > 0 || !argument) {
        throw new TemplateRenderError(`Bloco inválido: ${raw}.`);
      }
      const path = assertPath(argument);
      if (helper === "if" || helper === "unless") {
        const node: TemplateNode = {
          type: "if",
          path,
          negate: helper === "unless",
          then: [],
          otherwise: [],
        };
        push(node);
        stack.push({ kind: helper, nodes: node.then, node, inElse: false });
      } else if (helper === "each") {
        const node: TemplateNode = { type: "each", path, body: [] };
        push(node);
        stack.push({ kind: "each", nodes: node.body, node, inElse: false });
      } else {
        throw new TemplateRenderError(`Bloco não suportado: ${raw}.`);
      }
      continue;
    }

    if (body === "else") {
      const frame = current();
      if ((frame.kind !== "if" && frame.kind !== "unless") || frame.inElse) {
        throw new TemplateRenderError("{{else}} fora de um bloco {{#if}}.");
      }
      const node = frame.node as Extract<TemplateNode, { type: "if" }>;
      frame.nodes = node.otherwise;
      frame.inElse = true;
      continue;
    }

    if (body.startsWith("/")) {
      const closing = body.slice(1).trim();
      const frame = current();
      if (frame.kind === "root" || frame.kind !== closing) {
        throw new TemplateRenderError(`Fechamento inesperado: ${raw}.`);
      }
      stack.pop();
      continue;
    }

    push({ type: "value", path: assertPath(body) });
  }

  if (cursor < template.length) push({ type: "text", value: template.slice(cursor) });
  if (stack.length > 1) {
    throw new TemplateRenderError(`Bloco {{#${current().kind}}} sem fechamento.`);
  }
  return root.nodes;
}

function lookup(context: unknown, path: string): unknown {
  let value: unknown = context;
  for (const segment of path.split(".")) {
    if (segment === "this") continue;
    if (value === null || typeof value !== "object" || !(segment in value)) {
      throw new TemplateRenderError(`Campo "${path}" não existe nos dados do documento.`);
    }
    value = (value as Record<string, unknown>)[segment];
  }
  return value;
}

const ESCAPES: Record<string, string> = {
  "&": "&amp;",
  "<": "&lt;",
  ">": "&gt;",
  '"': "&quot;",
  "'": "&#x27;",
  "`": "&#x60;",
  "=": "&#x3D;",
};

export function escapeHtml(value: unknown): string {
  if (value === null || value === undefined) return "";
  let text: string;
  if (typeof value === "string") text = value;
  else if (typeof value === "number" || typeof value === "boolean" || typeof value === "bigint") {
    text = String(value);
  } else {
    throw new TemplateRenderError("Placeholders só aceitam texto, número ou booleano.");
  }
  return text.replace(/[&<>"'`=]/g, (character) => ESCAPES[character] ?? character);
}

function truthy(value: unknown): boolean {
  if (Array.isArray(value)) return value.length > 0;
  return Boolean(value);
}

function renderNodes(nodes: TemplateNode[], context: unknown): string {
  let output = "";
  for (const node of nodes) {
    if (node.type === "text") output += node.value;
    else if (node.type === "value") output += escapeHtml(lookup(context, node.path));
    else if (node.type === "if") {
      const condition = truthy(lookup(context, node.path)) !== node.negate;
      output += renderNodes(condition ? node.then : node.otherwise, context);
    } else {
      const list = lookup(context, node.path);
      if (!Array.isArray(list)) {
        throw new TemplateRenderError(`Campo "${node.path}" precisa ser uma lista.`);
      }
      for (const item of list) output += renderNodes(node.body, item);
    }
  }
  return output;
}

/** Lista os placeholders usados por um modelo (útil para validar variáveis). */
export function listTemplatePlaceholders(template: string): string[] {
  const found = new Set<string>();
  const walk = (nodes: TemplateNode[], prefix: string) => {
    for (const node of nodes) {
      if (node.type === "value") found.add(prefix + node.path);
      else if (node.type === "if") {
        found.add(prefix + node.path);
        walk(node.then, prefix);
        walk(node.otherwise, prefix);
      } else if (node.type === "each") {
        found.add(prefix + node.path);
        walk(node.body, `${prefix}${node.path}[].`);
      }
    }
  };
  walk(parse(template), "");
  return [...found];
}

export function renderTemplate(template: string, data: unknown): string {
  return renderNodes(parse(template), data);
}
