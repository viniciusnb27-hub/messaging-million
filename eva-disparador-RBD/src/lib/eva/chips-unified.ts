import type { ChipPoolOverview, ChipPoolStage } from "@/lib/eva/chip-pool-client";
import type { WarmupOverview, WarmupPoolMember } from "@/lib/eva/warmup-client";

/**
 * Tela única "Chips": junta o que o banco já sabe de cada chip (devices), o aquecimento
 * (automind-warmup) e o grupo de chips (eva_chip_pool_overview) numa só descrição em português.
 * Regras puras, testadas sem rede. A Eva decide o papel de cada chip; o dono só vê o estado e
 * as ações que fazem sentido naquele estado. Todos os chips são da MobiMedical.
 */
export type ChipState = "disconnected" | "quarantine" | "warming" | "ready" | "selling" | "retired";

export type ChipTone = "neutral" | "warning" | "success" | "danger";

export type ChipAction = "reconnect" | "warm" | "release" | "retire" | "resolve";

export type ChipDeviceRow = {
  id: string;
  name: string;
  status: string;
  phone_number: string | null;
  failure_streak?: number | null;
  circuit_open_until?: string | null;
};

export type ChipHealth = { label: string; tone: ChipTone };

export type ChipView = {
  deviceId: string;
  name: string;
  phone: string | null;
  state: ChipState;
  stateLabel: string;
  tone: ChipTone;
  /** Papel decidido pela Eva, em uma frase. */
  role: string;
  /** Ex.: "Dia 3 de 7". Só quando está aquecendo. */
  progress: string | null;
  health: ChipHealth;
  /** Linha de uso do dia, quando o chip está trabalhando. */
  usage: string | null;
  /** Aviso curto abaixo do estado (ex.: a conferência que falta). */
  note: string | null;
  actions: ChipAction[];
};

export const CHIP_STATE_LABELS: Record<ChipState, string> = {
  selling: "Conectado e vendendo",
  warming: "Aquecendo",
  disconnected: "Desconectado — reconectar",
  quarantine: "Em quarentena",
  ready: "Conectado — pronto para aquecer",
  retired: "Aposentado",
};

export const CHIP_ACTION_LABELS: Record<ChipAction, string> = {
  reconnect: "Reconectar com QR",
  warm: "Aquecer",
  release: "Liberar para venda",
  retire: "Aposentar",
  resolve: "Registrar conferência",
};

export const IN_AGENT_LABEL = "Em uso por agente";
const IN_AGENT_ROLE = "Atendendo por um agente: a Eva usa este chip nas vendas";
const IN_AGENT_NOTE = "Em uso por agente. Para aquecer, tire o chip do agente antes.";

const STATE_ORDER: Record<ChipState, number> = {
  disconnected: 0,
  quarantine: 1,
  warming: 2,
  ready: 3,
  selling: 4,
  retired: 5,
};

const STATE_TONE: Record<ChipState, ChipTone> = {
  selling: "success",
  warming: "warning",
  disconnected: "danger",
  quarantine: "danger",
  ready: "neutral",
  retired: "neutral",
};

type Inputs = {
  devices: readonly ChipDeviceRow[];
  warmup: WarmupOverview | null;
  pool: ChipPoolOverview | null;
  now?: number;
};

/** Chip próprio: o servidor confirmou que não há pedido da Salvy por trás dele. */
export function isOwnChip(item: { salvyChip?: boolean }): boolean {
  return item.salvyChip === false;
}

/**
 * O aquecimento automático roda com o servidor liberado. O orçamento de chips só é exigido
 * de chip comprado pela Salvy; chip próprio (own = true) não depende dele.
 */
export function autoWarmupOn(warmup: WarmupOverview | null, own = false): boolean {
  return Boolean(warmup && warmup.automindEnabled && (warmup.enabled || own));
}

/** O dia em que o chip está (1 a N): dias já cumpridos + o de hoje, sem passar do total. */
export function warmupDay(member: WarmupPoolMember): { day: number; total: number } {
  const total = Math.max(member.automind.requiredDays, 1);
  return { day: Math.min(Math.max(member.automind.daysInWarmup, 0) + 1, total), total };
}

export function chipHealth(device: ChipDeviceRow, now: number): ChipHealth {
  if (device.status !== "connected") return { label: "Sem conexão", tone: "danger" };
  if (device.circuit_open_until && Date.parse(device.circuit_open_until) > now) {
    return { label: "Pausado por falhas seguidas", tone: "danger" };
  }
  const streak = device.failure_streak ?? 0;
  if (streak >= 3) return { label: `Instável: ${streak} falhas seguidas`, tone: "warning" };
  if (streak > 0) return { label: "Atenção: houve falha recente", tone: "warning" };
  return { label: "Saudável", tone: "success" };
}

function roleFor(state: ChipState, stage: ChipPoolStage | undefined): string {
  switch (state) {
    case "selling":
      return stage === "rampa"
        ? "Entrando em ritmo: a Eva usa com volume reduzido"
        : "Atendimento e disparos, conforme a Eva decide";
    case "warming":
      return "Aquecendo: ainda não fala com clientes";
    case "ready":
      return "Sem papel ainda: aquece antes de vender";
    case "quarantine":
      return "Em descanso: a Eva não usa este chip";
    case "disconnected":
      return "Parado até reconectar";
    default:
      return "Fora de uso";
  }
}

function usageFor(view: ChipPoolOverview | null, deviceId: string): string | null {
  const cap = view?.chips?.find((chip) => chip.deviceId === deviceId)?.capacity;
  if (!cap?.inPool || cap.limit === undefined || !cap.used) return null;
  return `Hoje: ${cap.used.total} de ${cap.limit} mensagens`;
}

/** Descreve cada chip: estado, papel, saúde e as ações que valem agora. */
export function buildChipViews({ devices, warmup, pool, now = Date.now() }: Inputs): ChipView[] {
  const members = new Map((warmup?.pool ?? []).map((member) => [member.deviceId, member]));
  const candidates = new Set((warmup?.candidates ?? []).map((candidate) => candidate.deviceId));
  const candidateInfo = new Map(
    (warmup?.candidates ?? []).map((candidate) => [candidate.deviceId, candidate]),
  );
  const capacity = new Map((pool?.chips ?? []).map((chip) => [chip.deviceId, chip.capacity]));
  const canManageWarmup = warmup?.ownerCanManage === true;
  const canManagePool = pool?.ownerCanManage === true;
  const canManage = canManageWarmup || canManagePool;

  const views = devices.map((device): ChipView => {
    const member = members.get(device.id);
    const own = isOwnChip(member ?? candidateInfo.get(device.id) ?? {});
    const autoOn = autoWarmupOn(warmup, own);
    const cap = capacity.get(device.id);
    const stage = cap?.inPool ? cap.stage : undefined;
    const automind = member?.automind;
    const connected = device.status === "connected";
    const unconfirmed = Boolean(automind && (automind.status === "unknown" || automind.stale));
    const insideWarmup = Boolean(
      automind &&
      !automind.released &&
      (["enrolling", "enrolled", "unknown", "removing"].includes(automind.status) ||
        automind.stale),
    );

    // Chip com agente ativo/draining não aquece: o servidor recusa (e o aviso fica claro).
    const inAgent = Boolean(
      member?.inSalesRotation || candidateInfo.get(device.id)?.inSalesRotation,
    );

    let state: ChipState;
    if (stage === "aposentado" || (member && !member.active)) state = "retired";
    else if (stage === "quarentena") state = "quarantine";
    else if (!connected) state = "disconnected";
    else if (insideWarmup || stage === "aquecimento") state = "warming";
    else if (candidates.has(device.id) && !inAgent) state = "ready";
    else state = "selling";

    const actions: ChipAction[] = [];
    if (state === "disconnected") actions.push("reconnect");
    if (state === "ready" && canManageWarmup && autoOn && !inAgent) actions.push("warm");
    if (state === "warming") {
      const viaWarmup = canManageWarmup && Boolean(member?.active) && !automind?.released;
      const viaStage = !member && canManagePool;
      if (viaWarmup || viaStage) actions.push("release");
    }
    if (state === "warming" && canManageWarmup && unconfirmed) actions.push("resolve");
    if (state === "quarantine" && canManagePool) actions.push("release");
    if (state !== "retired" && canManage) actions.push("retire");

    let progress: string | null = null;
    if (state === "warming" && member) {
      const { day, total } = warmupDay(member);
      progress = `Dia ${day} de ${total}`;
    }
    let note: string | null = null;
    if (inAgent && state === "selling") {
      note = IN_AGENT_NOTE;
    } else if (state === "warming" && unconfirmed) {
      note = "O aquecimento não confirmou. Confira e registre para a Eva seguir.";
    } else if (state === "ready" && !autoOn && canManageWarmup) {
      note = own
        ? "Aquecimento automático aguardando liberação do servidor."
        : "Aquecimento automático desligado: ligue em Integrações para aquecer.";
    }

    const stateLabel =
      state === "warming" && progress
        ? `Aquecendo — ${progress.toLowerCase()}`
        : inAgent && state === "selling"
          ? IN_AGENT_LABEL
          : CHIP_STATE_LABELS[state];

    return {
      deviceId: device.id,
      name: device.name,
      phone: device.phone_number,
      state,
      stateLabel,
      tone: STATE_TONE[state],
      role: inAgent && state === "selling" ? IN_AGENT_ROLE : roleFor(state, stage),
      progress,
      health: chipHealth(device, now),
      usage: state === "selling" ? usageFor(pool, device.id) : null,
      note,
      actions,
    };
  });

  return views
    .map((view, index) => ({ view, index }))
    .sort((a, b) => STATE_ORDER[a.view.state] - STATE_ORDER[b.view.state] || a.index - b.index)
    .map(({ view }) => view);
}

export type ChipCounts = Record<ChipState, number> & { total: number; attention: number };

export function countChips(views: readonly ChipView[]): ChipCounts {
  const counts: ChipCounts = {
    selling: 0,
    warming: 0,
    disconnected: 0,
    quarantine: 0,
    ready: 0,
    retired: 0,
    total: views.length,
    attention: 0,
  };
  for (const view of views) counts[view.state] += 1;
  counts.attention = counts.disconnected + counts.quarantine;
  return counts;
}

/** Ordem de leitura do selo do topo: só aparece quando o aquecimento foi lido. */
export function autoWarmupBadge(
  warmup: WarmupOverview | null,
): { on: boolean; label: string } | null {
  if (!warmup) return null;
  const own = [...(warmup.pool ?? []), ...(warmup.candidates ?? [])].some(isOwnChip);
  if (autoWarmupOn(warmup, own)) return { on: true, label: "Aquecimento automático: ligado" };
  // Chip próprio não tem orçamento: só falta o servidor liberar.
  if (own && !warmup.automindEnabled) {
    return { on: false, label: "Aquecimento automático: aguardando liberação do servidor" };
  }
  return { on: false, label: "Aquecimento automático: desligado — ligar em Integrações" };
}

/** Atalho do aquecimento automático (cartão do fornecedor) e da compra de chips (Salvy). */
export const AUTO_WARMUP_HREF = "/integracoes?i=automind";
export const SALVY_HREF = "/integracoes?i=salvy";
