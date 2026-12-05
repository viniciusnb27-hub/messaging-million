// Aba "Agentes" da tela Fluxos e Agentes: agentes reais (/agents) e robôs que antes eram motores
// escondidos (follow-up, cobrança, pós-consulta, conciliação, humano B2B, supervisor).
// Regra e dados ficam no banco (eva_agentes_unificados_overview, eva_robot_get/save/restore,
// eva_robot_runtime_save, eva_agent_*); aqui só catálogo, leitura defensiva e textos em português.
import { createRpcCaller } from "@/lib/eva/rpc";
import { num, numOrNull, rec, str } from "@/lib/eva/json-parse";

export type RobotKey =
  | "followup"
  | "cobranca"
  | "pos_consulta"
  | "conciliacao"
  | "humano_b2b"
  | "supervisor";

export type RoleGroup = "venda" | "suporte" | "pos_venda";
export const isRoleGroup = (value: unknown): value is RoleGroup =>
  value === "venda" || value === "suporte" || value === "pos_venda";

export type RobotInfo = {
  key: RobotKey;
  /** Seção da tela: robôs nunca são de venda. */
  group: RoleGroup;
  name: string;
  level: string;
  funcao: string;
  product: string;
  /** Tem textos que a Diretoria edita. */
  hasTexts: boolean;
  /** Manda mensagem ao cliente (voz faz sentido). */
  sendsMessages: boolean;
  /** Gasta IA (modelo e teto de tokens fazem sentido). */
  usesAi: boolean;
  variables: string[];
};

export const ROBOTS: RobotInfo[] = [
  {
    key: "followup",
    group: "pos_venda",
    name: "Follow-up",
    level: "N1",
    funcao: "Retoma a conversa de quem parou de responder, com mensagens prontas.",
    product: "Telemedicina (MobiMedical)",
    hasTexts: true,
    sendsMessages: true,
    usesAi: false,
    variables: ["nome", "link", "campanha", "oferta"],
  },
  {
    key: "cobranca",
    group: "pos_venda",
    name: "Cobrança (régua)",
    level: "N4",
    funcao: "Lembra e cobra a mensalidade antes e depois do vencimento.",
    product: "Telemedicina (MobiMedical)",
    hasTexts: true,
    sendsMessages: true,
    usesAi: false,
    variables: [
      "nome",
      "valor",
      "vencimento",
      "link",
      "data_suspensao",
      "valor_com_desconto",
      "desconto",
      "meses",
    ],
  },
  {
    key: "pos_consulta",
    group: "pos_venda",
    name: "Pós-consulta",
    level: "N3",
    funcao: "Pergunta a nota da consulta e, se foi bem, pede indicação.",
    product: "Telemedicina (MobiMedical)",
    hasTexts: true,
    sendsMessages: true,
    usesAi: false,
    variables: ["nome", "link"],
  },
  {
    key: "conciliacao",
    group: "pos_venda",
    name: "Conciliação",
    level: "N4",
    funcao: "Confere todo dia o que o Asaas, os contratos e a LSX dizem de cada pagamento.",
    product: "Financeiro",
    hasTexts: false,
    sendsMessages: false,
    usesAi: false,
    variables: [],
  },
  {
    key: "humano_b2b",
    group: "suporte",
    name: "Humano B2B",
    level: "Regra",
    funcao: "Passa para um vendedor as empresas com 5 vidas ou mais, com o resumo da conversa.",
    product: "Telemedicina (MobiMedical)",
    hasTexts: false,
    sendsMessages: false,
    usesAi: false,
    variables: [],
  },
  {
    key: "supervisor",
    group: "suporte",
    name: "Supervisor",
    level: "Flow",
    funcao: "Vigia o Flow de hora em hora e avisa quando um cliente está no lugar errado.",
    product: "Todos os produtos",
    hasTexts: false,
    sendsMessages: false,
    usesAi: true,
    variables: [],
  },
];

export const robotInfo = (key: string): RobotInfo | undefined => ROBOTS.find((r) => r.key === key);
export const isRobotKey = (value: string | null | undefined): value is RobotKey =>
  Boolean(value && ROBOTS.some((r) => r.key === value));

export type Runtime = { aiModel: string; maxTokens: number; voiceEnabled: boolean };
export const DEFAULT_RUNTIME: Runtime = {
  aiModel: "gpt-6-luna",
  maxTokens: 400,
  voiceEnabled: false,
};
export const AI_MODELS = [{ value: "gpt-6-luna", label: "gpt-6-luna" }];
export const MAX_TOKENS_MIN = 50;
export const MAX_TOKENS_MAX = 1500;

export function parseRuntime(value: unknown): Runtime {
  const r = rec(value);
  return {
    // Só o gpt-6-luna: valor antigo salvo (gpt-4o-mini, gpt-4.1-mini) aparece como Luna.
    aiModel: AI_MODELS.some((m) => m.value === str(r.ai_model))
      ? (str(r.ai_model) as string)
      : DEFAULT_RUNTIME.aiModel,
    maxTokens: num(r.max_tokens) || DEFAULT_RUNTIME.maxTokens,
    voiceEnabled: r.voice_enabled === true,
  };
}
const runtimeToJson = (r: Runtime) => ({
  ai_model: r.aiModel,
  max_tokens: r.maxTokens,
  voice_enabled: r.voiceEnabled,
});

export type TodayNumbers = {
  conversas: number | null;
  vendas: number | null;
  custoCents: number | null;
  extra: number | null;
};

export type RobotOverview = {
  key: RobotKey;
  /** null = regra sempre ativa, sem chave de ligar. */
  enabled: boolean | null;
  today: TodayNumbers;
  runtime: Runtime;
};
/** Desempenho dos últimos 7 dias de um agente (null = o banco ainda não informa). */
export type Metrics7d = {
  enviadas: number | null;
  respostas: number | null;
  vendas: number | null;
  sair: number | null;
  custoCents: number | null;
};
export const EMPTY_METRICS_7D: Metrics7d = {
  enviadas: null,
  respostas: null,
  vendas: null,
  sair: null,
  custoCents: null,
};
export type AgentOverview = {
  id: string;
  /** null = sem grupo definido. */
  roleGroup: RoleGroup | null;
  publicos: { id: string; nome: string }[];
  metrics7d: Metrics7d;
  today: TodayNumbers;
  runtime: Runtime;
};
export type Overview = {
  robots: RobotOverview[];
  agents: AgentOverview[];
  voiceFlag: boolean;
  /** Flag eva.agentes_publicos: OFF = árvore só de leitura. */
  publicosFlag: boolean;
};

function parseMetrics7d(value: unknown): Metrics7d {
  const m = rec(value);
  if (Object.keys(m).length === 0) return EMPTY_METRICS_7D;
  return {
    enviadas: numOrNull(m.enviadas),
    respostas: numOrNull(m.respostas),
    vendas: numOrNull(m.vendas),
    sair: numOrNull(m.sair),
    custoCents: numOrNull(m.custo_cents),
  };
}

export function parseOverview(raw: unknown): Overview {
  const root = rec(raw);
  const list = (v: unknown): unknown[] => (Array.isArray(v) ? v : []);
  const robots: RobotOverview[] = [];
  for (const item of list(root.robots)) {
    const r = rec(item);
    const key = str(r.key);
    if (!isRobotKey(key)) continue;
    robots.push({
      key,
      enabled: typeof r.enabled === "boolean" ? r.enabled : null,
      today: {
        conversas: numOrNull(r.conversations_today),
        vendas: null,
        custoCents: null,
        extra: numOrNull(r.extra_today),
      },
      runtime: parseRuntime(r.runtime),
    });
  }
  const agents: AgentOverview[] = [];
  for (const item of list(root.agents)) {
    const a = rec(item);
    const id = str(a.id);
    if (!id) continue;
    const publicos = (Array.isArray(a.publicos) ? a.publicos : []).flatMap((item) => {
      const p = rec(item);
      const pid = str(p.id);
      const nome = str(p.nome);
      return pid && nome ? [{ id: pid, nome }] : [];
    });
    agents.push({
      id,
      roleGroup: isRoleGroup(a.role_group) ? a.role_group : null,
      publicos,
      metrics7d: parseMetrics7d(a.metrics_7d),
      today: {
        conversas: numOrNull(a.conversations_today),
        vendas: numOrNull(a.sales_today),
        custoCents: numOrNull(a.ai_cost_cents_today),
        extra: null,
      },
      runtime: parseRuntime(a.runtime),
    });
  }
  return {
    robots,
    agents,
    voiceFlag: root.voice_flag === true,
    publicosFlag: root.publicos_flag === true,
  };
}

export type RobotText = { key: string; body: string; custom: boolean };
export type VersionRow = { version: number; note: string | null; createdAt: string | null };
export type RobotSettings = {
  businessStart: string | null;
  businessEnd: string | null;
  maxPerChipDay: number | null;
};
export type RobotDetail = {
  robot: RobotKey;
  enabled: boolean | null;
  texts: RobotText[];
  settings: RobotSettings;
  runtime: Runtime;
  versions: VersionRow[];
};

export function parseVersions(raw: unknown): VersionRow[] {
  return (Array.isArray(raw) ? raw : []).map((item) => {
    const v = rec(item);
    return { version: num(v.version), note: str(v.note), createdAt: str(v.created_at) };
  });
}

export function parseRobotDetail(raw: unknown): RobotDetail {
  const r = rec(raw);
  const s = rec(r.settings);
  const texts = (Array.isArray(r.texts) ? r.texts : []).map((item) => {
    const t = rec(item);
    return { key: str(t.key) ?? "", body: str(t.body) ?? "", custom: t.custom === true };
  });
  return {
    robot: (str(r.robot) as RobotKey) ?? "followup",
    enabled: typeof r.enabled === "boolean" ? r.enabled : null,
    texts: texts.filter((t) => t.key),
    settings: {
      businessStart: str(s.business_start),
      businessEnd: str(s.business_end),
      maxPerChipDay: numOrNull(s.max_per_chip_day),
    },
    runtime: parseRuntime(r.runtime),
    versions: parseVersions(r.versions),
  };
}

// ── Rótulos em português ─────────────────────────────────────────────────────────────────
const FOLLOWUP_KINDS: Record<string, string> = {
  lead_no_reply: "Lead sem resposta",
  proposal_pending: "Proposta sem aceite",
  signup_incomplete: "Cadastro no portal incompleto",
  payment_abandoned: "Link de pagamento não pago",
  ad_lead_opener: "Abertura de lead de anúncio (variação)",
  ad_lead_no_reply: "Lead de anúncio sem resposta",
  ad_lead_plan_offer: "Oferta do plano depois da consulta grátis",
};
const OTHER_TEXTS: Record<string, string> = {
  "dunning.D_MINUS_3": "3 dias antes do vencimento",
  "dunning.D0": "No dia do vencimento",
  "dunning.D_PLUS_1": "1 dia de atraso",
  "dunning.D_PLUS_3": "3 dias de atraso",
  "dunning.PRE_SUSPENSION": "Aviso antes de suspender",
  "retention.offer": "Oferta para quem quer cancelar",
  satisfaction_survey: "Pesquisa de satisfação (nota de 0 a 10)",
  referral_request: "Pedido de indicação",
};

export function textLabel(key: string): string {
  if (OTHER_TEXTS[key]) return OTHER_TEXTS[key];
  const [kind, step] = key.split(".");
  const base = FOLLOWUP_KINDS[kind];
  return base ? `${base}${step ? `, passo ${step}` : ""}` : key;
}

export const VARIABLE_HINTS: Record<string, string> = {
  nome: "primeiro nome",
  link: "link",
  campanha: "campanha",
  oferta: "oferta",
  valor: "valor",
  vencimento: "vencimento",
  data_suspensao: "data da suspensão",
  valor_com_desconto: "valor com desconto",
  desconto: "desconto",
  meses: "meses",
};

export function unknownVariables(body: string, allowed: string[]): string[] {
  const found = [...body.matchAll(/\{\{([^}]*)\}\}/g)].map((m) => m[1]);
  return [...new Set(found.filter((v) => !allowed.includes(v)))];
}

const ERROR_TEXT: Record<string, string> = {
  robot_window_8_20: "O horário precisa ficar entre 8h e 20h.",
  robot_text_unknown_variable:
    "Tem uma variável que não existe no texto (confira as chaves {{ }}).",
  robot_text_length: "Um dos textos está curto ou comprido demais.",
  robot_text_unknown_key: "Esse texto não existe mais.",
  robot_version_not_found: "Essa versão não foi encontrada.",
  patient_principal_access_denied: "Só a Diretoria pode alterar.",
  agent_not_found: "Este agente não está mais disponível.",
};
export function robotErrorText(
  error: unknown,
  fallback = "Não foi possível concluir. Tente de novo.",
): string {
  const message = error instanceof Error ? error.message : (str(rec(error).message) ?? "");
  for (const [code, text] of Object.entries(ERROR_TEXT)) {
    if (message.includes(code)) return text;
  }
  return fallback;
}

export function formatCents(cents: number | null): string {
  if (cents === null) return "—";
  return (cents / 100).toLocaleString("pt-BR", { style: "currency", currency: "BRL" });
}
export const countOrDash = (value: number | null): string => (value === null ? "—" : String(value));

export function robotStatusLabel(enabled: boolean | null): string {
  if (enabled === null) return "Sempre ativo";
  return enabled ? "Ligado" : "Desligado";
}

// ── Supervisor (W7): resumo somente leitura ─────────────────────────────────────────────
export type SupervisorSummary = {
  enabled: boolean | null;
  checksToday: number | null;
  openIssues: number | null;
  fixed: number | null;
};
export function parseSupervisorSummary(raw: unknown): SupervisorSummary {
  const r = rec(raw);
  const pick = (...keys: string[]) => {
    for (const k of keys) if (r[k] !== undefined) return numOrNull(r[k]);
    return null;
  };
  const flag = r.ligado ?? r.enabled;
  return {
    enabled: typeof flag === "boolean" ? flag : null,
    checksToday: pick("checagens_hoje", "checks_today"),
    openIssues: pick("problemas_abertos", "open_issues"),
    fixed: pick("corrigidos", "fixed", "corrigidos_hoje"),
  };
}

// ── Chamadas ─────────────────────────────────────────────────────────────────────────────
const call = createRpcCaller("agentes_unificados_rpc_failed");

export async function fetchOverview(empresaId: string): Promise<Overview> {
  return parseOverview(await call("eva_agentes_unificados_overview", { p_empresa: empresaId }));
}

/** O Supervisor é da W7; se a função ainda não existir no banco, o cartão fica "em preparação". */
export async function fetchSupervisorSummary(empresaId: string): Promise<SupervisorSummary | null> {
  try {
    return parseSupervisorSummary(await call("eva_supervisor_resumo", { p_empresa: empresaId }));
  } catch {
    return null;
  }
}

export async function fetchRobot(empresaId: string, robot: RobotKey): Promise<RobotDetail> {
  return parseRobotDetail(await call("eva_robot_get", { p_empresa: empresaId, p_robot: robot }));
}

export async function saveRobot(
  empresaId: string,
  robot: RobotKey,
  input: { texts: Record<string, string>; settings: RobotSettings; runtime: Runtime; note: string },
): Promise<void> {
  const settings: Record<string, unknown> = {};
  if (input.settings.businessStart) settings.business_start = input.settings.businessStart;
  if (input.settings.businessEnd) settings.business_end = input.settings.businessEnd;
  if (input.settings.maxPerChipDay !== null)
    settings.max_per_chip_day = input.settings.maxPerChipDay;
  await call("eva_robot_save", {
    p_empresa: empresaId,
    p_robot: robot,
    p_payload: { texts: input.texts, settings, runtime: runtimeToJson(input.runtime) },
    p_note: input.note.trim() || null,
  });
}

export async function restoreRobot(
  empresaId: string,
  robot: RobotKey,
  version: number,
): Promise<void> {
  await call("eva_robot_restore", { p_empresa: empresaId, p_robot: robot, p_version: version });
}

export async function saveRuntime(
  empresaId: string,
  subject: string,
  runtime: Runtime,
): Promise<void> {
  await call("eva_robot_runtime_save", {
    p_empresa: empresaId,
    p_subject: subject,
    p_runtime: runtimeToJson(runtime),
  });
}

export async function fetchAgentVersions(
  empresaId: string,
  agentId: string,
): Promise<{ runtime: Runtime; versions: VersionRow[] }> {
  const r = rec(await call("eva_agent_versions", { p_empresa: empresaId, p_agent: agentId }));
  return { runtime: parseRuntime(r.runtime), versions: parseVersions(r.versions) };
}

export async function snapshotAgentPrompt(
  empresaId: string,
  agentId: string,
  prompt: string,
  previous: string,
): Promise<void> {
  await call("eva_agent_prompt_snapshot", {
    p_empresa: empresaId,
    p_agent: agentId,
    p_prompt: prompt,
    p_previous: previous,
    p_note: null,
  });
}

export async function restoreAgentPrompt(
  empresaId: string,
  agentId: string,
  version: number,
): Promise<void> {
  await call("eva_agent_prompt_restore", {
    p_empresa: empresaId,
    p_agent: agentId,
    p_version: version,
  });
}
