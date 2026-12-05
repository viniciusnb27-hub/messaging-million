/**
 * Painel "Hoje" do disparo (tela Campanhas). Um único RPC (eva_disparo_hoje) devolve
 * o dia inteiro; aqui ficam o tipo, a leitura e as frases em PT-BR, sem React.
 */
import { evaRpc } from "@/integrations/supabase/rpc";

export type DisparoAlertCode =
  | "sair_alto"
  | "bloqueio_alto"
  | "custo_ia_atencao"
  | "custo_ia_estourado";

export type DisparoAlert = {
  code: DisparoAlertCode | string;
  level: "alert" | "warning";
  value: number;
  limit: number | null;
};

export type DisparoHoje = {
  generatedAt: string;
  day: string;
  sent: number;
  goal: number;
  replies: number;
  conversations: { active: number; transferred: number; evaMessages: number };
  proposals: { sent: number; accepted: number; confirmed: number };
  payments: { count: number; cents: number };
  aiCost: { cents: number; calls: number; capCents: number | null; status: string };
  chips: {
    active: number;
    paused: number;
    blocked: number;
    offline: number;
    warming: number;
    total: number;
  };
  optOuts: { count: number; pct: number; limitPct: number };
  blockRate: { pct: number; limitPct: number };
  alerts: DisparoAlert[];
};

export const disparoHojeQueryKey = (empresaId: string) =>
  ["eva", "campaigns", "disparo-hoje", empresaId] as const;

const num = (value: unknown): number => {
  const parsed = Number(value);
  return Number.isFinite(parsed) ? parsed : 0;
};

/** Aceita o JSON cru do banco e garante número em todo campo que a tela soma ou divide. */
export function normalizeDisparoHoje(raw: unknown): DisparoHoje {
  const root = (raw ?? {}) as Record<string, unknown>;
  const at = (key: string) => (root[key] ?? {}) as Record<string, unknown>;
  const cap = at("aiCost").capCents;
  return {
    generatedAt: String(root.generatedAt ?? ""),
    day: String(root.day ?? ""),
    sent: num(root.sent),
    goal: num(root.goal),
    replies: num(root.replies),
    conversations: {
      active: num(at("conversations").active),
      transferred: num(at("conversations").transferred),
      evaMessages: num(at("conversations").evaMessages),
    },
    proposals: {
      sent: num(at("proposals").sent),
      accepted: num(at("proposals").accepted),
      confirmed: num(at("proposals").confirmed),
    },
    payments: { count: num(at("payments").count), cents: num(at("payments").cents) },
    aiCost: {
      cents: num(at("aiCost").cents),
      calls: num(at("aiCost").calls),
      capCents: cap === null || cap === undefined ? null : num(cap),
      status: String(at("aiCost").status ?? "ok"),
    },
    chips: {
      active: num(at("chips").active),
      paused: num(at("chips").paused),
      blocked: num(at("chips").blocked),
      offline: num(at("chips").offline),
      warming: num(at("chips").warming),
      total: num(at("chips").total),
    },
    optOuts: {
      count: num(at("optOuts").count),
      pct: num(at("optOuts").pct),
      limitPct: num(at("optOuts").limitPct),
    },
    blockRate: { pct: num(at("blockRate").pct), limitPct: num(at("blockRate").limitPct) },
    alerts: Array.isArray(root.alerts)
      ? (root.alerts as DisparoAlert[]).map((alert) => ({
          code: String(alert.code),
          level: alert.level === "alert" ? "alert" : "warning",
          value: num(alert.value),
          limit: alert.limit === null || alert.limit === undefined ? null : num(alert.limit),
        }))
      : [],
  };
}

export async function fetchDisparoHoje(empresaId: string): Promise<DisparoHoje> {
  const { data, error } = await evaRpc("eva_disparo_hoje", { p_empresa_id: empresaId });
  if (error) throw new Error(error.message ?? "eva_disparo_hoje");
  return normalizeDisparoHoje(data);
}

/** Percentual inteiro de `part` sobre `whole`, travado em 0–100 (sem meta, 0). */
export function percentOf(part: number, whole: number): number {
  if (!(whole > 0) || !(part > 0)) return 0;
  return Math.min(100, Math.round((part * 100) / whole));
}

const brl = new Intl.NumberFormat("pt-BR", { style: "currency", currency: "BRL" });
export const formatCents = (cents: number): string => brl.format(cents / 100);

const pct = (value: number) => `${value.toLocaleString("pt-BR", { maximumFractionDigits: 1 })}%`;

/** Frase do alerta, sem código nem jargão. */
export function alertMessage(alert: DisparoAlert): string {
  switch (alert.code) {
    case "sair_alto":
      return `Muita gente pedindo para sair: ${pct(alert.value)} dos envios de hoje (limite ${pct(alert.limit ?? 0)}). Vale pausar e revisar a mensagem.`;
    case "bloqueio_alto":
      return `Muitos números com problema: ${pct(alert.value)} pausados ou bloqueados (limite ${pct(alert.limit ?? 0)}). Vale reduzir o ritmo.`;
    case "custo_ia_estourado":
      return `O custo de IA de hoje passou do teto (${formatCents(alert.value)} de ${formatCents(alert.limit ?? 0)}).`;
    case "custo_ia_atencao":
      return `O custo de IA de hoje está perto do teto (${formatCents(alert.value)} de ${formatCents(alert.limit ?? 0)}).`;
    default:
      return "Há um ponto de atenção no disparo de hoje.";
  }
}

/** Resumo de uma linha da saúde dos números (chips). */
export function chipsSummary(chips: DisparoHoje["chips"]): string {
  const parts = [`${chips.active} ativo${chips.active === 1 ? "" : "s"}`];
  if (chips.paused) parts.push(`${chips.paused} pausado${chips.paused === 1 ? "" : "s"}`);
  if (chips.blocked) parts.push(`${chips.blocked} bloqueado${chips.blocked === 1 ? "" : "s"}`);
  if (chips.offline) parts.push(`${chips.offline} fora do ar`);
  if (chips.warming) parts.push(`${chips.warming} aquecendo`);
  return parts.join(" · ");
}
