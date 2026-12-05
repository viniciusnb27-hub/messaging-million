// Públicos: cadastro em árvore (porte + CNAE + público-pai + agente, com herança) que diz qual
// agente atende cada tipo de lead. Regra e dados ficam no banco (eva_publicos_overview,
// eva_publicos_configure, eva_agent_set_group, eva_agent_resolve_preview); aqui só leitura
// defensiva, árvore e textos em português. As RPCs são da frente A e ainda não estão no catálogo
// tipado, por isso a chamada é crua (rawRpc) com o formato do contrato.
import { rawRpc } from "@/integrations/supabase/rpc";
import { rec, str } from "@/lib/eva/json-parse";

export type PublicoPapel = "venda" | "suporte" | "pos_venda";
export type PublicoPorte = "mei" | "empresa" | "qualquer";
export type ResolveSource = "publico" | "herdado" | "padrao" | "nenhum" | "desligado";

export const PAPEIS: { value: PublicoPapel; label: string }[] = [
  { value: "venda", label: "Venda" },
  { value: "suporte", label: "Suporte" },
  { value: "pos_venda", label: "Pós-venda e Cobrança" },
];
export const PORTES: { value: PublicoPorte; label: string }[] = [
  { value: "qualquer", label: "Qualquer porte" },
  { value: "mei", label: "MEI" },
  { value: "empresa", label: "Empresa" },
];

export const papelLabel = (papel: string | null | undefined): string =>
  PAPEIS.find((p) => p.value === papel)?.label ?? "Sem grupo";
export const porteLabel = (porte: string | null | undefined): string =>
  PORTES.find((p) => p.value === porte)?.label ?? "Qualquer porte";

export const isPapel = (value: unknown): value is PublicoPapel =>
  value === "venda" || value === "suporte" || value === "pos_venda";
const isPorte = (value: unknown): value is PublicoPorte =>
  value === "mei" || value === "empresa" || value === "qualquer";

export type Publico = {
  id: string;
  nome: string;
  papel: PublicoPapel;
  porte: PublicoPorte;
  cnaePrefixes: string[];
  parentId: string | null;
  agentId: string | null;
  agentName: string | null;
  agentStatus: string | null;
  resolvedAgentId: string | null;
  resolvedAgentName: string | null;
  herdadoDe: string | null;
  ativo: boolean;
  ordem: number;
};

export type PublicosOverview = { flagEnabled: boolean; publicos: Publico[] };

const list = (v: unknown): unknown[] => (Array.isArray(v) ? v : []);
const orderNum = (v: unknown): number => (Number.isFinite(Number(v)) ? Number(v) : 0);

export function parsePublicosOverview(raw: unknown): PublicosOverview {
  const root = rec(raw);
  const publicos: Publico[] = [];
  for (const item of list(root.publicos)) {
    const p = rec(item);
    const id = str(p.id);
    const nome = str(p.nome);
    if (!id || !nome) continue;
    publicos.push({
      id,
      nome,
      papel: isPapel(p.papel) ? p.papel : "venda",
      porte: isPorte(p.porte) ? p.porte : "qualquer",
      cnaePrefixes: list(p.cnae_prefixes).filter((c): c is string => typeof c === "string"),
      parentId: str(p.parent_id),
      agentId: str(p.agent_id),
      agentName: str(p.agent_name),
      agentStatus: str(p.agent_status),
      resolvedAgentId: str(p.resolved_agent_id),
      resolvedAgentName: str(p.resolved_agent_name),
      herdadoDe: str(p.herdado_de),
      ativo: p.ativo !== false,
      ordem: orderNum(p.ordem),
    });
  }
  return { flagEnabled: root.flag_enabled === true, publicos };
}

// ── Árvore ───────────────────────────────────────────────────────────────────────────────
export type PublicoNode = { publico: Publico; depth: number; children: PublicoNode[] };

/** Monta a árvore (raízes = sem pai ou com pai que não veio na lista); ordena por `ordem` e nome. */
export function buildTree(publicos: Publico[]): PublicoNode[] {
  const ids = new Set(publicos.map((p) => p.id));
  const byParent = new Map<string | null, Publico[]>();
  for (const p of publicos) {
    const key = p.parentId && ids.has(p.parentId) ? p.parentId : null;
    byParent.set(key, [...(byParent.get(key) ?? []), p]);
  }
  const seen = new Set<string>();
  const build = (parent: string | null, depth: number): PublicoNode[] =>
    (byParent.get(parent) ?? [])
      .sort((a, b) => a.ordem - b.ordem || a.nome.localeCompare(b.nome, "pt-BR"))
      .filter((p) => !seen.has(p.id))
      .map((p) => {
        seen.add(p.id);
        return { publico: p, depth, children: build(p.id, depth + 1) };
      });
  return build(null, 0);
}

export function flattenTree(nodes: PublicoNode[]): PublicoNode[] {
  return nodes.flatMap((n) => [n, ...flattenTree(n.children)]);
}

/** O que a árvore mostra como agente do público: o próprio, "herda de …" ou nada. */
export function agentLine(p: Publico, byId: Map<string, Publico>): string {
  if (!p.ativo) return "Desligado";
  if (p.agentId && p.agentName) return p.agentName;
  if (p.resolvedAgentName) {
    const origem = p.herdadoDe ? (byId.get(p.herdadoDe)?.nome ?? null) : null;
    return origem ? `herda de ${origem} (${p.resolvedAgentName})` : `herda ${p.resolvedAgentName}`;
  }
  return "Sem agente";
}

export function cnaeLabel(prefixes: string[]): string {
  return prefixes.length ? prefixes.join(", ") : "Todos os CNAEs";
}

/** Só dígitos, sem repetir, separando por vírgula, espaço ou ponto e vírgula. */
export function parseCnaeInput(text: string): string[] {
  const parts = text
    .split(/[\s,;]+/)
    .map((t) => t.replace(/\D/g, ""))
    .filter(Boolean);
  return [...new Set(parts)];
}

// ── Preview do roteador ──────────────────────────────────────────────────────────────────
export type ResolvePreview = {
  agentId: string | null;
  publicoId: string | null;
  publicoNome: string | null;
  source: ResolveSource;
  herdadoDe: string | null;
};

const SOURCES: ResolveSource[] = ["publico", "herdado", "padrao", "nenhum", "desligado"];

export function parseResolvePreview(raw: unknown): ResolvePreview {
  const r = rec(raw);
  const source = SOURCES.find((s) => s === r.source) ?? "nenhum";
  return {
    agentId: str(r.agent_id),
    publicoId: str(r.publico_id),
    publicoNome: str(r.publico_nome),
    source,
    herdadoDe: str(r.herdado_de),
  };
}

export const SOURCE_LABEL: Record<ResolveSource, string> = {
  publico: "Do próprio público",
  herdado: "Herdado do público-pai",
  padrao: "Agente padrão",
  nenhum: "Nenhum agente",
  desligado: "Recurso desligado",
};

// ── Erros ────────────────────────────────────────────────────────────────────────────────
const ERROR_TEXT: Record<string, string> = {
  publico_cycle: "Esse público-pai criaria um ciclo na árvore.",
  publico_parent_invalid: "O público-pai precisa ser da mesma empresa.",
  publico_agent_invalid: "O agente precisa ser da mesma empresa.",
  publico_name_required: "Dê um nome ao público.",
  publico_not_found: "Esse público não existe mais.",
  agent_not_found: "Este agente não está mais disponível.",
  invalid_group: "Grupo inválido.",
  patient_principal_access_denied: "Só a Diretoria pode alterar.",
  not_c_level: "Só a Diretoria pode alterar.",
};

export function publicosErrorText(
  error: unknown,
  fallback = "Não foi possível concluir. Tente de novo.",
): string {
  const message = error instanceof Error ? error.message : (str(rec(error).message) ?? "");
  for (const [code, text] of Object.entries(ERROR_TEXT)) {
    if (message.includes(code)) return text;
  }
  return fallback;
}

// ── Chamadas ─────────────────────────────────────────────────────────────────────────────
async function call(name: string, args: Record<string, unknown>): Promise<unknown> {
  const { data, error } = await rawRpc(name, args);
  if (error) throw new Error(error.message || `publicos_rpc_failed:${name}`);
  return data;
}

export async function fetchPublicosOverview(empresaId: string): Promise<PublicosOverview> {
  return parsePublicosOverview(await call("eva_publicos_overview", { p_empresa: empresaId }));
}

export type PublicoInput = {
  id?: string;
  nome: string;
  papel: PublicoPapel;
  porte: PublicoPorte;
  cnaePrefixes: string[];
  parentId: string | null;
  agentId: string | null;
  ativo: boolean;
  ordem: number;
};

export function publicoToJson(input: PublicoInput): Record<string, unknown> {
  return {
    ...(input.id ? { id: input.id } : {}),
    nome: input.nome.trim(),
    papel: input.papel,
    porte: input.porte,
    cnae_prefixes: input.cnaePrefixes,
    parent_id: input.parentId,
    agent_id: input.agentId,
    ativo: input.ativo,
    ordem: input.ordem,
  };
}

export type ConfigureAction = "upsert" | "disable" | "delete";

export async function configurePublico(
  empresaId: string,
  action: ConfigureAction,
  publico: Record<string, unknown>,
  reason: string,
): Promise<void> {
  await call("eva_publicos_configure", {
    p_empresa: empresaId,
    p_action: action,
    p_publico: publico,
    p_idempotency_key: crypto.randomUUID(),
    p_reason: reason,
  });
}

export async function setAgentGroup(
  empresaId: string,
  agentId: string,
  group: PublicoPapel | null,
): Promise<void> {
  await call("eva_agent_set_group", { p_empresa: empresaId, p_agent: agentId, p_group: group });
}

export async function previewResolve(
  empresaId: string,
  papel: PublicoPapel,
  porte: PublicoPorte,
  cnae: string | null,
): Promise<ResolvePreview> {
  return parseResolvePreview(
    await call("eva_agent_resolve_preview", {
      p_empresa: empresaId,
      p_papel: papel,
      p_porte: porte,
      p_cnae: cnae,
    }),
  );
}
