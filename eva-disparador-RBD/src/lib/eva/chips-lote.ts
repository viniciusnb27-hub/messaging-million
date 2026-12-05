import type { ChipView } from "@/lib/eva/chips-unified";
import type { WarmupOverview } from "@/lib/eva/warmup-client";

/**
 * Chips em lote (tela Chips, no computador): nomes do lote, fila de QR e quem pode entrar em cada
 * ação em massa. Regras puras, testadas sem rede. As chamadas ao servidor ficam em
 * `chips-lote-client.ts`.
 */

export const MAX_BATCH = 100;
/** Intervalo entre duas criações de instância no provedor (limite de ritmo). */
export const BATCH_PACE_MS = 2_000;
export const BATCH_PRODUCT_KEY = "MOBIMEDICAL";
export const BATCH_PRODUCT_LABEL = "MobiMedical";

const PREFIX_RE = /^[\p{L}\p{N} ._-]{1,40}$/u;
const FIRST_RE = /^\d{1,6}$/;

export type BatchForm = { prefix: string; first: string; quantity: string };

export type BatchPlan =
  | { ok: false; error: string }
  | {
      ok: true;
      /** Todos os nomes do lote, na ordem (Chip010 … Chip079). */
      names: string[];
      /** Os que ainda não existem e serão criados. */
      toCreate: string[];
      /** Os que já existem na tela e serão pulados. */
      skipped: string[];
    };

const norm = (name: string) => name.trim().toLocaleLowerCase("pt-BR");

/** Monta os nomes do lote. O primeiro número digitado manda no zero à esquerda ("010" vira 010, 011…). */
export function planBatch(form: BatchForm, existingNames: readonly string[]): BatchPlan {
  const prefix = form.prefix.trim();
  if (!PREFIX_RE.test(prefix)) {
    return { ok: false, error: "Informe o prefixo do nome (até 40 letras ou números)." };
  }
  const first = form.first.trim();
  if (!FIRST_RE.test(first)) {
    return { ok: false, error: "O primeiro número deve ter só dígitos, por exemplo 010." };
  }
  const quantity = Number(form.quantity);
  if (!Number.isInteger(quantity) || quantity < 1) {
    return { ok: false, error: "Informe quantos chips criar." };
  }
  if (quantity > MAX_BATCH) {
    return { ok: false, error: `O lote tem no máximo ${MAX_BATCH} chips por vez.` };
  }
  const start = Number(first);
  const width = Math.max(first.length, String(start + quantity - 1).length);
  const names = Array.from(
    { length: quantity },
    (_, index) => `${prefix}${String(start + index).padStart(width, "0")}`,
  );
  const existing = new Set(existingNames.map(norm));
  const toCreate = names.filter((name) => !existing.has(norm(name)));
  const skipped = names.filter((name) => existing.has(norm(name)));
  if (toCreate.length === 0) {
    return { ok: false, error: "Todos esses nomes já existem. Troque o prefixo ou o número." };
  }
  return { ok: true, names, toCreate, skipped };
}

/** Tempo de criação em minutos, arredondado para cima (mínimo 1). */
export function estimateMinutes(count: number, paceMs = BATCH_PACE_MS): number {
  return Math.max(1, Math.ceil((count * (paceMs + 1_500)) / 60_000));
}

/* ------------------------------------------------------------------ fila de QR */

export type QueueView = {
  /** Chip que está na tela agora; null quando todos conectaram. */
  currentId: string | null;
  connected: number;
  total: number;
  /** Quantos ainda esperam, contando o da tela. */
  pending: number;
  done: boolean;
};

/**
 * A fila anda sozinha: o chip da tela é o primeiro da ordem que ainda não conectou. "Pular"
 * manda o chip para o fim da ordem; quem conecta sai da tela sem ninguém clicar.
 */
export function queueView(order: readonly string[], statusById: Record<string, string>): QueueView {
  const pendingIds = order.filter((id) => statusById[id] !== "connected");
  return {
    currentId: pendingIds[0] ?? null,
    connected: order.length - pendingIds.length,
    total: order.length,
    pending: pendingIds.length,
    done: order.length > 0 && pendingIds.length === 0,
  };
}

/** Manda o chip da tela para o fim da fila. Com um só chip pendente não há para onde pular. */
export function skipCurrent(
  order: readonly string[],
  statusById: Record<string, string>,
): string[] {
  const { currentId, pending } = queueView(order, statusById);
  if (!currentId || pending < 2) return [...order];
  return [...order.filter((id) => id !== currentId), currentId];
}

/* ------------------------------------------------------------ ações em massa */

export type BulkAction = "product" | "warm" | "release" | "connect";

export type BulkEligibility = Record<BulkAction, string[]>;

/**
 * Quem entra em cada ação em massa. Só chip elegível: o que a ação individual já permitiria.
 * - produto: chip em uso que ainda não é da MobiMedical;
 * - aquecer: chip conectado e pronto para aquecer, com o aquecimento automático liberado;
 * - liberar: chip aquecendo que já cumpriu os dias e foi confirmado pelo aquecimento;
 * - conectar: chip sem conexão (entra na fila de QR).
 */
export function bulkEligibility(input: {
  views: readonly ChipView[];
  warmup: WarmupOverview | null;
  deviceProducts: Readonly<Record<string, string | null>>;
}): BulkEligibility {
  const { views, warmup, deviceProducts } = input;
  const members = new Map((warmup?.pool ?? []).map((member) => [member.deviceId, member]));
  const out: BulkEligibility = { product: [], warm: [], release: [], connect: [] };
  for (const view of views) {
    if (view.state !== "retired" && deviceProducts[view.deviceId] !== BATCH_PRODUCT_KEY) {
      out.product.push(view.deviceId);
    }
    if (view.actions.includes("warm")) out.warm.push(view.deviceId);
    if (view.actions.includes("reconnect")) out.connect.push(view.deviceId);
    if (view.state === "warming" && view.actions.includes("release")) {
      const state = members.get(view.deviceId)?.automind;
      const required = state?.requiredDays ?? warmup?.requiredDays ?? 7;
      if (
        state &&
        state.status === "enrolled" &&
        !state.stale &&
        (state.ready || state.daysInWarmup >= required)
      ) {
        out.release.push(view.deviceId);
      }
    }
  }
  return out;
}

export type BulkResult = {
  ok: string[];
  failed: { deviceId: string; name: string; reason: string }[];
};

/** Frase curta do resultado de uma ação em massa. */
export function bulkSummary(done: string, result: BulkResult): string {
  if (result.failed.length === 0) return `${result.ok.length} chips ${done}.`;
  if (result.ok.length === 0) return "Nenhum chip foi concluído. Veja os motivos abaixo.";
  return `${result.ok.length} chips ${done}; ${result.failed.length} não puderam ser concluídos.`;
}

export const BULK_COPY: Record<
  BulkAction,
  { button: string; title: string; body: string; confirm: string; done: string }
> = {
  product: {
    button: `Atribuir à ${BATCH_PRODUCT_LABEL}`,
    title: `Atribuir à ${BATCH_PRODUCT_LABEL}?`,
    body: `Os chips abaixo passam a atender o produto ${BATCH_PRODUCT_LABEL}. Nenhuma mensagem é enviada.`,
    confirm: `Atribuir à ${BATCH_PRODUCT_LABEL}`,
    done: "atribuídos",
  },
  warm: {
    button: "Aquecer todos",
    title: "Aquecer todos os chips prontos?",
    body: "A Eva coloca estes chips para aquecer. Durante o aquecimento eles não entram no rodízio de venda e nenhuma mensagem deles vira lead. Ao cumprir os dias, ficam prontos para liberar.",
    confirm: "Aquecer todos",
    done: "enviados ao aquecimento",
  },
  release: {
    button: "Liberar todos para venda",
    title: "Liberar todos para venda?",
    body: "Só entram chips que cumpriram os dias de aquecimento. A Eva passa a usar estes chips nas vendas, começando com volume reduzido.",
    confirm: "Liberar todos",
    done: "liberados para venda",
  },
  connect: {
    button: "Conectar em fila",
    title: "Conectar em fila?",
    body: "Mostra um QR por vez em tela cheia e avança sozinho quando o chip conecta.",
    confirm: "Começar a fila",
    done: "na fila",
  },
};
