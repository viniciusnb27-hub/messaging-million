/**
 * Saúde dos canais (Diretoria → Sistema EVA).
 *
 * Interpreta `eva_channel_health_status()`: último estado ok · atenção · caído de cada canal
 * (aparelho WhatsApp, e-mail, webhook, pedidos, filas e Edge Functions). Só leitura.
 */

export type ChannelStatus = "ok" | "atencao" | "caido";
export type ChannelKind = "whatsapp" | "email" | "webhook" | "pedidos" | "fila" | "edge";

export type ChannelHealthRow = {
  kind: ChannelKind;
  ref: string;
  label: string;
  empresa: string | null;
  status: ChannelStatus;
  reason: string | null;
  lastEventAt: string | null;
  since: string | null;
};

export type ChannelHealth = {
  flagOn: boolean;
  notifyOn: boolean;
  summary: Record<ChannelStatus, number>;
  rows: ChannelHealthRow[];
};

export const CHANNEL_KIND_LABEL: Record<ChannelKind, string> = {
  whatsapp: "WhatsApp",
  email: "E-mail",
  webhook: "Webhooks",
  pedidos: "Pedidos",
  fila: "Filas e workers",
  edge: "Edge Functions",
};

export const CHANNEL_STATUS_LABEL: Record<ChannelStatus, string> = {
  ok: "Ok",
  atencao: "Atenção",
  caido: "Caído",
};

const REASON_LABEL: Record<string, string> = {
  desconectado: "Desconectado ou QR expirado",
  circuito_aberto: "Envio pausado por falhas",
  falhas_seguidas: "Falhas seguidas",
  sem_checagem: "Sem checagem recente",
  fila_parada: "Fila parada",
  fila_atrasada: "Fila atrasada",
  falhas_na_hora: "Muitas falhas na última hora",
  inbox_parada: "Eventos recebidos sem processar",
  inbox_atrasada: "Eventos recebidos atrasados",
  conexao_com_erro: "Conexão do canal com erro",
  eventos_parados: "Eventos de pedido parados",
  eventos_descartados: "Eventos descartados nas últimas 24 h",
  sem_batimento: "Sem sinal de vida do worker",
  taxa_de_erro_alta: "Taxa de erro alta na última hora",
};

export function channelReasonLabel(reason: string | null): string {
  if (!reason) return "";
  return REASON_LABEL[reason] ?? reason;
}

type Obj = Record<string, unknown>;
const KINDS: readonly string[] = Object.keys(CHANNEL_KIND_LABEL);
const STATUSES: readonly string[] = ["ok", "atencao", "caido"];

function obj(value: unknown): Obj | null {
  return value && typeof value === "object" && !Array.isArray(value) ? (value as Obj) : null;
}
function str(value: unknown): string | null {
  return typeof value === "string" && value ? value : null;
}
function num(value: unknown): number {
  const n = Number(value);
  return Number.isFinite(n) ? n : 0;
}

/** Interpreta a resposta da RPC; devolve null quando o formato não é o esperado. */
export function parseChannelHealth(raw: unknown): ChannelHealth | null {
  const root = obj(raw);
  if (!root || !Array.isArray(root.canais)) return null;
  const rows: ChannelHealthRow[] = [];
  for (const item of root.canais) {
    const c = obj(item);
    if (!c) continue;
    const kind = str(c.kind);
    const status = str(c.status);
    if (!kind || !KINDS.includes(kind) || !status || !STATUSES.includes(status)) continue;
    rows.push({
      kind: kind as ChannelKind,
      ref: str(c.ref) ?? "",
      label: str(c.label) ?? kind,
      empresa: str(c.empresa),
      status: status as ChannelStatus,
      reason: str(c.motivo),
      lastEventAt: str(c.ultimo_evento),
      since: str(c.desde),
    });
  }
  const resumo = obj(root.resumo);
  return {
    flagOn: root.flag_ligada === true,
    notifyOn: root.aviso_externo_ligado === true,
    summary: {
      ok: num(resumo?.ok),
      atencao: num(resumo?.atencao),
      caido: num(resumo?.caido),
    },
    rows,
  };
}

/** Pior estado entre os canais lidos. */
export function worstChannelStatus(health: ChannelHealth): ChannelStatus {
  if (health.summary.caido > 0) return "caido";
  if (health.summary.atencao > 0) return "atencao";
  return "ok";
}
