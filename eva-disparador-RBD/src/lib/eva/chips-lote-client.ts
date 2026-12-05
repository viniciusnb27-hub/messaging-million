import { supabase } from "@/integrations/supabase/client";
import { evaRpc } from "@/integrations/supabase/rpc";
import { looksPortuguese } from "@/lib/eva/conversation-errors";
import { BATCH_PACE_MS, BATCH_PRODUCT_KEY, type BulkResult } from "@/lib/eva/chips-lote";
import { runChipAction } from "@/lib/eva/chips-actions";
import type { ChipView } from "@/lib/eva/chips-unified";
import type { ChipPoolOverview } from "@/lib/eva/chip-pool-client";
import {
  automindResultMessage,
  enrollChipInAutomind,
  setWarmupPool,
  type AutomindResult,
  type WarmupOverview,
} from "@/lib/eva/warmup-client";

/**
 * Chamadas ao servidor da tela Chips em lote. Só reaproveita o que já existe:
 * `device-create-instance` (cria a instância e vincula à empresa), `eva_set_device_product`,
 * `automind-warmup` e as ações individuais de `chips-actions`. Nada é novo no servidor.
 */

type FunctionError = { message?: string; context?: unknown } | null;

/** Lê o status HTTP e a frase do servidor de um erro de `functions.invoke`. */
export async function readFailure(
  error: unknown,
): Promise<{ status: number | null; message: string | null }> {
  const context = (error as FunctionError)?.context;
  let status: number | null = null;
  let message: string | null = null;
  if (typeof Response !== "undefined" && context instanceof Response) {
    status = context.status;
    try {
      const payload = (await context.clone().json()) as { error?: unknown; hint?: unknown };
      const raw =
        typeof payload?.error === "string"
          ? payload.error
          : (payload?.error as { message?: unknown } | undefined)?.message;
      if (typeof raw === "string" && raw.trim()) message = raw.trim();
    } catch {
      // Sem corpo JSON: vale só o status.
    }
  }
  return { status, message };
}

async function reasonFor(error: unknown, fallback: string): Promise<string> {
  const { status, message } = await readFailure(error);
  if (status === 403) return "Sem permissão para esta operação.";
  if (message && looksPortuguese(message)) return message;
  const own = (error as { message?: unknown } | null)?.message;
  if (typeof own === "string" && looksPortuguese(own)) return own;
  return fallback;
}

/** Roda `fn` sobre os itens com no máximo `limit` ao mesmo tempo. */
export async function mapPool<T, R>(
  items: readonly T[],
  limit: number,
  fn: (item: T, index: number) => Promise<R>,
): Promise<R[]> {
  const out = new Array<R>(items.length);
  let next = 0;
  const worker = async () => {
    while (next < items.length) {
      const index = next++;
      out[index] = await fn(items[index], index);
    }
  };
  await Promise.all(Array.from({ length: Math.min(limit, items.length) }, worker));
  return out;
}

/* ------------------------------------------------------------ criar em lote */

export type BatchCreated = { id: string; name: string };

export type BatchCreateResult = {
  created: BatchCreated[];
  failed: { name: string; reason: string }[];
  /** Não atribuídos ao produto (o chip foi criado; falta só a atribuição). */
  productFailed: string[];
  /** O servidor pediu para esperar (limite de criações por hora): para aqui. */
  paused: boolean;
  /** O dono cancelou. */
  stopped: boolean;
  /** Nomes que não foram tentados (por pausa ou cancelamento). */
  remaining: string[];
};

export type BatchCreateInput = {
  names: readonly string[];
  empresaId: string;
  assignProduct: boolean;
  pace?: number;
  onProgress?: (done: number, total: number, current: string) => void;
  shouldStop?: () => boolean;
  sleep?: (ms: number) => Promise<void>;
};

const defaultSleep = (ms: number) => new Promise<void>((resolve) => setTimeout(resolve, ms));

/**
 * Cria as instâncias UAZAPI uma por vez, com intervalo entre elas. O servidor limita as criações
 * por hora: no primeiro "espere" o lote para e devolve o que falta, sem perder o que já foi criado.
 */
export async function createChipsInBatch(input: BatchCreateInput): Promise<BatchCreateResult> {
  const pace = input.pace ?? BATCH_PACE_MS;
  const sleep = input.sleep ?? defaultSleep;
  const result: BatchCreateResult = {
    created: [],
    failed: [],
    productFailed: [],
    paused: false,
    stopped: false,
    remaining: [],
  };
  const total = input.names.length;
  for (let index = 0; index < total; index += 1) {
    const name = input.names[index];
    if (input.shouldStop?.()) {
      result.stopped = true;
      result.remaining = input.names.slice(index);
      break;
    }
    input.onProgress?.(index, total, name);
    const { data, error } = await supabase.functions.invoke("device-create-instance", {
      body: { provider: "uazapi", name, empresa_id: input.empresaId },
    });
    if (error) {
      const { status } = await readFailure(error);
      if (status === 429) {
        result.paused = true;
        result.remaining = input.names.slice(index);
        break;
      }
      result.failed.push({
        name,
        reason: await reasonFor(error, "Não foi possível criar este chip."),
      });
    } else {
      const payload = data as { device?: { id?: string }; error?: string } | null;
      const id = payload?.device?.id;
      if (!id || payload?.error) {
        result.failed.push({ name, reason: "Não foi possível criar este chip." });
      } else {
        result.created.push({ id, name });
        if (input.assignProduct) {
          const { error: productError } = await evaRpc("eva_set_device_product", {
            p_device_id: id,
            p_empresa_id: input.empresaId,
            p_product_key: BATCH_PRODUCT_KEY,
          });
          if (productError) result.productFailed.push(name);
        }
      }
    }
    if (index < total - 1) await sleep(pace);
  }
  input.onProgress?.(total - result.remaining.length, total, "");
  return result;
}

/* ------------------------------------------------------------ ações em massa */

type Target = { deviceId: string; name: string };

const emptyResult = (): BulkResult => ({ ok: [], failed: [] });

/** Atribui o produto da MobiMedical a vários chips (4 por vez). */
export async function assignProductToChips(input: {
  empresaId: string;
  targets: readonly Target[];
  onProgress?: (done: number, total: number) => void;
}): Promise<BulkResult> {
  const result = emptyResult();
  let done = 0;
  await mapPool(input.targets, 4, async (target) => {
    const { error } = await evaRpc("eva_set_device_product", {
      p_device_id: target.deviceId,
      p_empresa_id: input.empresaId,
      p_product_key: BATCH_PRODUCT_KEY,
    });
    if (error) {
      const reason = looksPortuguese(error.message ?? "")
        ? (error.message as string)
        : "Não foi possível atribuir este chip agora.";
      result.failed.push({ ...target, reason });
    } else result.ok.push(target.deviceId);
    input.onProgress?.(++done, input.targets.length);
  });
  return result;
}

/** Libera vários chips para venda, um por vez, com a mesma regra do botão individual. */
export async function releaseChipsForSales(input: {
  empresaId: string;
  views: readonly ChipView[];
  warmup: WarmupOverview | null;
  pool: ChipPoolOverview | null;
  onProgress?: (done: number, total: number) => void;
}): Promise<BulkResult> {
  const result = emptyResult();
  let done = 0;
  await mapPool(input.views, 3, async (view) => {
    try {
      await runChipAction({
        action: "release",
        view,
        empresaId: input.empresaId,
        warmup: input.warmup,
        pool: input.pool,
        note: "Liberação em lote pela tela Chips",
      });
      result.ok.push(view.deviceId);
    } catch (error) {
      const message = error instanceof Error ? error.message : "";
      result.failed.push({
        deviceId: view.deviceId,
        name: view.name,
        reason: looksPortuguese(message) ? message : "Não foi possível liberar este chip.",
      });
    }
    input.onProgress?.(++done, input.views.length);
  });
  return result;
}

/** O servidor aceita 20 chips por chamada de aquecimento em lote. */
export const ENROLL_MANY_SIZE = 20;

type EnrollManyItem =
  | { deviceId: string; ok: true; automind: AutomindResult }
  | { deviceId: string; ok: false; code: string };

/**
 * Inscreve chips no aquecimento em fatias de 20 (`enroll_many`). Se o servidor ainda não conhece
 * o aquecimento em lote, cai para um chip por vez com a mesma regra.
 */
export async function enrollManyChips(
  empresaId: string,
  deviceIds: readonly string[],
): Promise<EnrollManyItem[]> {
  const out: EnrollManyItem[] = [];
  for (let i = 0; i < deviceIds.length; i += ENROLL_MANY_SIZE) {
    const slice = deviceIds.slice(i, i + ENROLL_MANY_SIZE);
    const { data, error } = await supabase.functions.invoke("automind-warmup", {
      body: { action: "enroll_many", empresaId, deviceIds: slice },
    });
    const results = (data as { results?: EnrollManyItem[] } | null)?.results;
    if (!error && Array.isArray(results)) {
      out.push(...results);
      continue;
    }
    const { status } = await readFailure(error);
    if (status !== 400) {
      const code = status === 403 ? "forbidden" : "automind_enroll_failed";
      out.push(...slice.map((deviceId): EnrollManyItem => ({ deviceId, ok: false, code })));
      continue;
    }
    // Servidor sem o lote: um chip por vez.
    for (const deviceId of slice) {
      try {
        const { automind } = await enrollChipInAutomind(empresaId, deviceId);
        out.push({ deviceId, ok: true, automind });
      } catch {
        out.push({ deviceId, ok: false, code: "automind_enroll_failed" });
      }
    }
  }
  return out;
}

/** Aquece vários chips: inscreve no grupo de aquecimento quem ainda não está e envia em lote. */
export async function warmChips(input: {
  empresaId: string;
  views: readonly ChipView[];
  warmup: WarmupOverview | null;
  onProgress?: (done: number, total: number) => void;
}): Promise<BulkResult> {
  const result = emptyResult();
  const memberIds = new Set(
    (input.warmup?.pool ?? []).filter((member) => member.active).map((member) => member.deviceId),
  );
  const ready: ChipView[] = [];
  let done = 0;
  await mapPool(input.views, 3, async (view) => {
    if (!memberIds.has(view.deviceId)) {
      try {
        await setWarmupPool({
          empresaId: input.empresaId,
          deviceId: view.deviceId,
          active: true,
          personaName: view.name.trim() || "Chip",
          reason: "Aquecimento em lote pela tela Chips",
        });
      } catch (error) {
        const message = error instanceof Error ? error.message : "";
        result.failed.push({
          deviceId: view.deviceId,
          name: view.name,
          reason: looksPortuguese(message) ? message : "Não foi possível preparar este chip.",
        });
        input.onProgress?.(++done, input.views.length);
        return;
      }
    }
    ready.push(view);
  });
  const names = new Map(ready.map((view) => [view.deviceId, view.name]));
  const items = await enrollManyChips(
    input.empresaId,
    ready.map((view) => view.deviceId),
  );
  for (const item of items) {
    const name = names.get(item.deviceId) ?? "Chip";
    if (item.ok && item.automind.called && item.automind.status === "enrolled") {
      result.ok.push(item.deviceId);
    } else if (item.ok) {
      result.failed.push({
        deviceId: item.deviceId,
        name,
        reason: automindResultMessage(item.automind),
      });
    } else {
      result.failed.push({
        deviceId: item.deviceId,
        name,
        reason: "O aquecimento recusou este chip agora. Confira a conexão e tente de novo.",
      });
    }
  }
  input.onProgress?.(input.views.length, input.views.length);
  return result;
}
