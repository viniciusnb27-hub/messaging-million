import { evaRpc } from "@/integrations/supabase/rpc";
import type { Lead, Stage } from "@/components/crm/types";

/**
 * Funil inteligente do CRM (Trem 47 / F5a). Só apresentação: as fases, o perfil vivo do lead, o
 * prazo por etapa e a fila humana vêm do banco (F4). Tudo atrás da flag `eva.crm_funnel_phases`;
 * com a flag desligada a tela do CRM fica como era.
 *
 * Os nomes das RPCs ficam todos em FUNNEL_RPC: se a F4 publicar outro nome, muda só aqui.
 */
export const FUNNEL_PHASES_FLAG = "eva.crm_funnel_phases";
export const COMMERCIAL_PIPELINE_NAME = /comercial.*mobimedical/i;

export const FUNNEL_RPC = {
  profiles: "eva_funnel_lead_profiles",
  history: "eva_funnel_lead_history",
  takeOver: "eva_funnel_take_over",
  sendLink: "eva_funnel_send_link",
  panel: "eva_funnel_panel",
} as const;

export type PhaseKey = "atrair" | "experimentar" | "converter" | "cliente" | "reter" | "saida";

export type PhaseInfo = {
  key: PhaseKey;
  label: string;
  /** Classes só com tokens do design system (ponto, faixa e fundo da fase). */
  dot: string;
  band: string;
};

export const FUNNEL_PHASES: ReadonlyArray<PhaseInfo> = [
  { key: "atrair", label: "Atrair", dot: "bg-info", band: "border-info/40 bg-info/10 text-info" },
  {
    key: "experimentar",
    label: "Experimentar",
    dot: "bg-warning",
    band: "border-warning/40 bg-warning/10 text-warning",
  },
  {
    key: "converter",
    label: "Converter",
    dot: "bg-primary",
    band: "border-primary/40 bg-primary/10 text-primary",
  },
  {
    key: "cliente",
    label: "Cliente",
    dot: "bg-success",
    band: "border-success/40 bg-success/10 text-success",
  },
  {
    key: "reter",
    label: "Reter",
    dot: "bg-destructive",
    band: "border-destructive/40 bg-destructive/10 text-destructive",
  },
];

/** Perdido não é uma das 5 fases: é a coluna de saída, separada. */
export const EXIT_PHASE: PhaseInfo = {
  key: "saida",
  label: "Saída",
  dot: "bg-muted-foreground",
  band: "border-border bg-muted text-muted-foreground",
};

export const ALL_PHASES: ReadonlyArray<PhaseInfo> = [...FUNNEL_PHASES, EXIT_PHASE];

export const phaseInfo = (key: PhaseKey) =>
  ALL_PHASES.find((phase) => phase.key === key) ?? FUNNEL_PHASES[0];

const PHASE_BY_KEY: Record<string, PhaseKey> = {
  NOVO_LEAD: "atrair",
  EM_CONTATO: "atrair",
  QUALIFICADO: "atrair",
  DEGUSTACAO: "experimentar",
  DEGUSTACAO_LIBERADA: "experimentar",
  DEGUSTACAO_REALIZADA: "experimentar",
  PROPOSTA: "converter",
  PROPOSTA_ENVIADA: "converter",
  AGUARDANDO_PAGAMENTO: "converter",
  AGUARDANDO_PAGAMENTO_INICIAL: "converter",
  CLIENTE_ATIVO: "cliente",
  CORTESIA: "cliente",
  EM_ATRASO: "reter",
  SUSPENSO: "reter",
  CANCELADO: "reter",
  PERDIDO: "saida",
};

const normalize = (value: string | null | undefined) =>
  (value ?? "")
    .normalize("NFD")
    .replace(/[̀-ͯ]/g, "")
    .toUpperCase()
    .replace(/[^A-Z0-9]+/g, "_")
    .replace(/^_|_$/g, "");

/** Fase da etapa: o campo da F4 (`funnel_phase`), o bloco, ou a chave da etapa. Nulo se não souber. */
export function phaseOfStage(
  stage: Pick<Stage, "funnel_key" | "funnel_block"> & { funnel_phase?: string | null },
): PhaseKey | null {
  for (const candidate of [stage.funnel_phase, stage.funnel_block]) {
    const key = normalize(candidate);
    const found = ALL_PHASES.find((phase) => normalize(phase.key) === key);
    if (found) return found.key;
  }
  return PHASE_BY_KEY[normalize(stage.funnel_key)] ?? null;
}

export type PhaseGroup<T> = {
  block: null;
  phase: PhaseKey | null;
  label: string;
  stages: T[];
};

/** Agrupa as etapas (já em ordem de posição) nas 5 fases. Etapa sem fase vai para "Outras etapas". */
export function groupStagesByPhase<
  T extends Pick<Stage, "funnel_key" | "funnel_block" | "position"> & {
    funnel_phase?: string | null;
  },
>(stages: ReadonlyArray<T>): PhaseGroup<T>[] {
  const ordered = [...stages].sort((a, b) => a.position - b.position);
  const groups: PhaseGroup<T>[] = ALL_PHASES.map((phase) => ({
    block: null,
    phase: phase.key,
    label: phase.label,
    stages: ordered.filter((stage) => phaseOfStage(stage) === phase.key),
  })).filter((group) => group.stages.length > 0);
  const rest = ordered.filter((stage) => phaseOfStage(stage) === null);
  if (rest.length) groups.push({ block: null, phase: null, label: "Outras etapas", stages: rest });
  return groups;
}

// ── Perfil vivo do lead ──────────────────────────────────────────────────────────────────────

export type Temperature = "quente" | "morna" | "fria";

export type LeadProfile = {
  leadId: string;
  temperature: Temperature | null;
  intent: string | null;
  objection: string | null;
  nextAction: string | null;
  suggestedPlan: string | null;
  bestTime: string | null;
  /** Nome de quem atende no lugar da Eva, quando há atendimento humano. */
  humanAgent: string | null;
  /** Valor do card em centavos: contrato, valor do lead, plano sugerido ou plano padrão. */
  valueCents: number | null;
  valueOrigin: "contrato" | "lead" | "plano_sugerido" | "plano_padrao" | null;
  /** Marca "Com vendedor" (a etapa COM_VENDEDOR saiu do quadro). */
  withSeller: boolean;
  needsHuman: boolean;
  /** Maior = mais urgente. */
  priority: number;
  queueReason: string | null;
  stageSince: string | null;
  stageDeadlineHours: number | null;
  overdue: boolean;
};

const text = (value: unknown) => (typeof value === "string" && value.trim() ? value.trim() : null);
const num = (value: unknown) => {
  if (value === null || value === undefined || value === "") return null;
  const parsed = typeof value === "number" ? value : Number(value);
  return Number.isFinite(parsed) ? parsed : null;
};

const TEMPERATURES: Temperature[] = ["quente", "morna", "fria"];
const VALUE_ORIGINS = ["contrato", "lead", "plano_sugerido", "plano_padrao"];

/** Valor mostrado no card (em reais): o do lead, ou o que o banco calculou pelo contrato/plano. */
export function effectiveLeadValue(lead: Pick<Lead, "value">, profile: LeadProfile | undefined) {
  if (lead.value !== null && lead.value > 0) return lead.value;
  if (profile?.valueCents != null && profile.valueCents > 0) return profile.valueCents / 100;
  return lead.value;
}

export function parseProfiles(raw: unknown): Map<string, LeadProfile> {
  const out = new Map<string, LeadProfile>();
  const rows = Array.isArray(raw) ? raw : [];
  for (const entry of rows) {
    if (!entry || typeof entry !== "object") continue;
    const row = entry as Record<string, unknown>;
    const leadId = text(row.lead_id);
    if (!leadId) continue;
    const temperature = text(row.temperatura)?.toLowerCase();
    const human = row.atendimento_humano;
    const humanAgent = typeof human === "string" ? text(human) : null;
    const priority = num(row.prioridade) ?? 0;
    out.set(leadId, {
      leadId,
      temperature: TEMPERATURES.includes(temperature as Temperature)
        ? (temperature as Temperature)
        : null,
      intent: text(row.intencao),
      objection: text(row.objecao),
      nextAction: text(row.proxima_acao),
      suggestedPlan: text(row.plano_sugerido),
      bestTime: text(row.melhor_horario),
      humanAgent,
      valueCents: num(row.valor_cents),
      valueOrigin: VALUE_ORIGINS.includes(text(row.valor_origem) as never)
        ? (text(row.valor_origem) as LeadProfile["valueOrigin"])
        : null,
      withSeller: row.com_vendedor === true || human === true || humanAgent !== null,
      needsHuman: row.precisa_humano === true,
      priority,
      queueReason: text(row.motivo_fila),
      stageSince: text(row.stage_since),
      stageDeadlineHours: num(row.prazo_horas),
      overdue: row.estourou_prazo === true,
    });
  }
  return out;
}

const HOUR_MS = 3_600_000;

/** Parado além do prazo da etapa: o banco avisa (`overdue`) ou calculamos com data + prazo. */
export function isOverdue(profile: LeadProfile | undefined, now = Date.now()) {
  if (!profile) return false;
  if (profile.overdue) return true;
  if (!profile.stageSince || !profile.stageDeadlineHours) return false;
  const since = Date.parse(profile.stageSince);
  return Number.isFinite(since) && now - since > profile.stageDeadlineHours * HOUR_MS;
}

export const isPriceObjection = (profile: LeadProfile | undefined) =>
  /pre[cç]o|caro|valor|desconto/i.test(profile?.objection ?? "");

// ── Filtros rápidos ──────────────────────────────────────────────────────────────────────────

export type QuickFilters = {
  hotOnly: boolean;
  overdueOnly: boolean;
  priceObjection: boolean;
  phase: PhaseKey | null;
};

export const EMPTY_QUICK_FILTERS: QuickFilters = {
  hotOnly: false,
  overdueOnly: false,
  priceObjection: false,
  phase: null,
};

export const countQuickFilters = (filters: QuickFilters) =>
  [filters.hotOnly, filters.overdueOnly, filters.priceObjection, filters.phase !== null].filter(
    Boolean,
  ).length;

export function applyQuickFilters(
  leads: ReadonlyArray<Lead>,
  profiles: ReadonlyMap<string, LeadProfile>,
  phaseByStage: ReadonlyMap<string, PhaseKey | null>,
  filters: QuickFilters,
  now = Date.now(),
) {
  if (!countQuickFilters(filters)) return [...leads];
  return leads.filter((lead) => {
    const profile = profiles.get(lead.id);
    if (filters.hotOnly && profile?.temperature !== "quente") return false;
    if (filters.overdueOnly && !isOverdue(profile, now)) return false;
    if (filters.priceObjection && !isPriceObjection(profile)) return false;
    if (filters.phase && phaseByStage.get(lead.stage_id) !== filters.phase) return false;
    return true;
  });
}

// ── Fila "Precisa de você" ───────────────────────────────────────────────────────────────────

export type QueueItem = { lead: Lead; profile: LeadProfile };

/** Quem espera atendimento humano, do mais urgente ao menos; empate: o que espera há mais tempo. */
export function buildHumanQueue(
  leads: ReadonlyArray<Lead>,
  profiles: ReadonlyMap<string, LeadProfile>,
): QueueItem[] {
  const items: QueueItem[] = [];
  for (const lead of leads) {
    const profile = profiles.get(lead.id);
    if (profile?.needsHuman) items.push({ lead, profile });
  }
  const since = (item: QueueItem) => Date.parse(item.profile.stageSince ?? item.lead.updated_at);
  return items.sort(
    (a, b) => b.profile.priority - a.profile.priority || (since(a) || 0) - (since(b) || 0),
  );
}

// ── RPCs (leitura e ações) ───────────────────────────────────────────────────────────────────

export async function fetchLeadProfiles(empresaId: string, leadIds: string[]) {
  if (!leadIds.length) return new Map<string, LeadProfile>();
  const { data, error } = await evaRpc(FUNNEL_RPC.profiles, {
    p_empresa_id: empresaId,
    p_lead_ids: leadIds,
  });
  if (error) throw new Error(error.message || "funnel_profiles_failed");
  return parseProfiles(data);
}

export type HistoryEvent = { id: string; at: string | null; action: string; reason: string | null };

export async function fetchLeadHistory(leadId: string): Promise<HistoryEvent[]> {
  const { data, error } = await evaRpc(FUNNEL_RPC.history, { p_lead_id: leadId });
  if (error) throw new Error(error.message || "funnel_history_failed");
  const rows = Array.isArray(data) ? data : [];
  return rows.flatMap((entry, index) => {
    if (!entry || typeof entry !== "object") return [];
    const row = entry as Record<string, unknown>;
    const action = text(row.acao);
    if (!action) return [];
    return [
      { id: text(row.id) ?? String(index), at: text(row.em), action, reason: text(row.motivo) },
    ];
  });
}

export async function takeOverLead(leadId: string) {
  const { error } = await evaRpc(FUNNEL_RPC.takeOver, { p_lead_id: leadId });
  if (error) throw new Error(error.message || "funnel_take_over_failed");
}

export type LinkKind = "pagamento" | "portal";

export async function sendLeadLink(leadId: string, kind: LinkKind) {
  const { error } = await evaRpc(FUNNEL_RPC.sendLink, { p_lead_id: leadId, p_kind: kind });
  if (error) throw new Error(error.message || "funnel_send_link_failed");
}

// ── Painel do funil (Diretoria) ──────────────────────────────────────────────────────────────

export type PanelStage = {
  stageId: string;
  name: string;
  phase: PhaseKey | null;
  leads: number;
  valueCents: number;
  entered: number;
  advanced: number;
  avgStalledHours: number | null;
  overdueLeads: number;
  /** 0 a 1; chance de virar cliente a partir desta etapa. */
  chance: number | null;
};

export type FunnelPanel = {
  stages: PanelStage[];
  revenueForecastCents: number;
  forecastFromServer: boolean;
};

/** O banco manda 0 a 100 (percentual); por segurança, valor até 1 é tratado como fração. */
export function normalizeChance(value: number | null) {
  if (value === null) return null;
  const clamped = Math.max(value, 0);
  return clamped <= 1 ? clamped : Math.min(clamped, 100) / 100;
}

export function parsePanel(raw: unknown): FunnelPanel {
  const root = raw && typeof raw === "object" ? (raw as Record<string, unknown>) : {};
  const list = Array.isArray(root.stages) ? root.stages : [];
  const stages: PanelStage[] = [];
  for (const entry of list) {
    if (!entry || typeof entry !== "object") continue;
    const row = entry as Record<string, unknown>;
    const name = text(row.name);
    if (!name) continue;
    const chancePct = num(row.chance);
    stages.push({
      stageId: text(row.stage_id) ?? name,
      name,
      phase: phaseOfStage({
        funnel_key: text(row.funnel_key),
        funnel_block: null,
        funnel_phase: text(row.fase),
      }),
      leads: num(row.leads) ?? 0,
      valueCents: num(row.value_cents) ?? 0,
      entered: num(row.entraram) ?? 0,
      advanced: num(row.avancaram) ?? 0,
      avgStalledHours: num(row.tempo_parado_horas),
      overdueLeads: num(row.parados_alem_prazo) ?? 0,
      // O banco manda a chance em percentual (0 a 100); aqui fica de 0 a 1.
      chance: normalizeChance(chancePct),
    });
  }
  const serverForecast = num(root.previsao_receita_cents);
  return {
    stages,
    revenueForecastCents: serverForecast ?? forecastRevenueCents(stages),
    forecastFromServer: serverForecast !== null,
  };
}

/** Previsão = chance × valor de cada etapa. Só usada quando o banco não manda a previsão. */
export const forecastRevenueCents = (stages: ReadonlyArray<PanelStage>) =>
  Math.round(stages.reduce((sum, stage) => sum + stage.valueCents * (stage.chance ?? 0), 0));

export const stageConversion = (stage: PanelStage) =>
  stage.entered > 0 ? stage.advanced / stage.entered : null;

/** Gargalos: etapas com mais parados além do prazo (empate: maior tempo parado). */
export function findBottlenecks(stages: ReadonlyArray<PanelStage>, limit = 3) {
  return [...stages]
    .filter((stage) => stage.overdueLeads > 0)
    .sort(
      (a, b) =>
        b.overdueLeads - a.overdueLeads || (b.avgStalledHours ?? 0) - (a.avgStalledHours ?? 0),
    )
    .slice(0, limit);
}

export async function fetchFunnelPanel(empresaId: string) {
  const { data, error } = await evaRpc(FUNNEL_RPC.panel, { p_empresa_id: empresaId });
  if (error) throw new Error(error.message || "funnel_panel_failed");
  return parsePanel(data);
}

// ── Funil de 13 etapas (botão da Diretoria) ──────────────────────────────────────────────────

export type Funnel13Status = { applied: boolean; appliedAt: string | null; flagOn: boolean };

export async function fetchFunnel13Status(
  empresaId: string,
  pipelineId: string,
): Promise<Funnel13Status> {
  const { data, error } = await evaRpc("eva_funnel13_status", {
    p_empresa_id: empresaId,
    p_pipeline_id: pipelineId,
  });
  if (error) throw new Error(error.message || "funnel13_status_failed");
  const row = data && typeof data === "object" ? (data as Record<string, unknown>) : {};
  return {
    applied: row.applied === true,
    appliedAt: text(row.appliedAt),
    flagOn: row.flagOn === true,
  };
}

export async function changeFunnel13(
  action: "apply" | "revert",
  empresaId: string,
  pipelineId: string,
) {
  const { error } = await evaRpc(
    action === "apply" ? "eva_funnel13_apply" : "eva_funnel13_revert",
    {
      p_empresa_id: empresaId,
      p_pipeline_id: pipelineId,
    },
  );
  if (error) throw new Error(error.message || "funnel13_change_failed");
}
