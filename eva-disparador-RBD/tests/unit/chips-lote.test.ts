import { beforeEach, describe, expect, it, vi } from "vitest";

const supabaseMocks = vi.hoisted(() => ({ invoke: vi.fn(), rpc: vi.fn() }));
vi.mock("@/integrations/supabase/client", () => ({
  supabase: { functions: { invoke: supabaseMocks.invoke }, rpc: supabaseMocks.rpc },
}));

const warmupMocks = vi.hoisted(() => ({
  setWarmupPool: vi.fn(),
  enrollChipInAutomind: vi.fn(),
  releaseChipForSales: vi.fn(),
}));
vi.mock("@/lib/eva/warmup-client", async (importOriginal) => ({
  ...(await importOriginal<typeof import("@/lib/eva/warmup-client")>()),
  ...warmupMocks,
}));

import {
  MAX_BATCH,
  bulkEligibility,
  bulkSummary,
  planBatch,
  queueView,
  skipCurrent,
} from "@/lib/eva/chips-lote";
import {
  assignProductToChips,
  createChipsInBatch,
  enrollManyChips,
  mapPool,
  releaseChipsForSales,
  warmChips,
} from "@/lib/eva/chips-lote-client";
import type { ChipView } from "@/lib/eva/chips-unified";
import type { AutomindState, WarmupOverview } from "@/lib/eva/warmup-client";

const view = (deviceId: string, patch: Partial<ChipView> = {}): ChipView => ({
  deviceId,
  name: `Chip ${deviceId}`,
  phone: null,
  state: "ready",
  stateLabel: "",
  tone: "neutral",
  role: "",
  progress: null,
  health: { label: "Saudável", tone: "success" },
  usage: null,
  note: null,
  actions: [],
  ...patch,
});

const automind = (patch: Partial<AutomindState> = {}): AutomindState => ({
  status: "enrolled",
  lastOperation: "enroll",
  lastTrigger: null,
  errorCode: null,
  enrolledAt: null,
  removedAt: null,
  stale: false,
  daysInWarmup: 7,
  requiredDays: 7,
  released: false,
  score: 90,
  ready: true,
  connected: true,
  healthScore: 1,
  failureStreak: 0,
  ...patch,
});

const warmupOf = (
  members: Array<{ id: string; state?: Partial<AutomindState> }>,
): WarmupOverview => ({
  mechanism: "automind",
  enabled: true,
  requiredDays: 7,
  budgetConfigured: true,
  ownerCanManage: true,
  automindEnabled: true,
  automindGate: null,
  candidates: [],
  pool: members.map(({ id, state }) => ({
    memberId: `m-${id}`,
    deviceId: id,
    deviceName: id,
    persona: "Ana",
    active: true,
    status: "connected",
    phoneSuffix: "0000",
    provider: "uazapi",
    inSalesRotation: false,
    automind: automind(state),
  })),
});

const httpError = (status: number, body: unknown = {}) => ({
  message: "Edge Function returned a non-2xx status code",
  context: new Response(JSON.stringify(body), { status }),
});

beforeEach(() => {
  vi.clearAllMocks();
});

describe("nomes do lote", () => {
  it("Chip010 até Chip079 com 70 chips", () => {
    const plan = planBatch({ prefix: "Chip", first: "010", quantity: "70" }, []);
    expect(plan.ok).toBe(true);
    if (!plan.ok) return;
    expect(plan.names).toHaveLength(70);
    expect(plan.names[0]).toBe("Chip010");
    expect(plan.names[69]).toBe("Chip079");
  });

  it("alarga o zero quando o último número tem mais dígitos", () => {
    const plan = planBatch({ prefix: "B-", first: "95", quantity: "10" }, []);
    expect(plan.ok && [plan.names[0], plan.names[9]]).toEqual(["B-095", "B-104"]);
  });

  it("pula os que já existem, sem diferenciar maiúscula, e recusa se todos existem", () => {
    const some = planBatch({ prefix: "Chip", first: "1", quantity: "3" }, [" chip2 "]);
    expect(some.ok && some.skipped).toEqual(["Chip2"]);
    expect(some.ok && some.toCreate).toEqual(["Chip1", "Chip3"]);
    const all = planBatch({ prefix: "Chip", first: "1", quantity: "1" }, ["Chip1"]);
    expect(all.ok).toBe(false);
  });

  it("valida prefixo, número, quantidade e o teto do lote", () => {
    expect(planBatch({ prefix: "", first: "1", quantity: "5" }, []).ok).toBe(false);
    expect(planBatch({ prefix: "Chip", first: "x", quantity: "5" }, []).ok).toBe(false);
    expect(planBatch({ prefix: "Chip", first: "1", quantity: "0" }, []).ok).toBe(false);
    const big = planBatch({ prefix: "Chip", first: "1", quantity: String(MAX_BATCH + 1) }, []);
    expect(big.ok).toBe(false);
    expect(planBatch({ prefix: "Chip", first: "1", quantity: String(MAX_BATCH) }, []).ok).toBe(
      true,
    );
  });
});

describe("fila de QR", () => {
  const status = (connected: string[], all: string[]) =>
    Object.fromEntries(all.map((id) => [id, connected.includes(id) ? "connected" : "connecting"]));

  it("mostra o primeiro que não conectou e conta os conectados", () => {
    const ids = ["a", "b", "c"];
    expect(queueView(ids, status([], ids))).toMatchObject({
      currentId: "a",
      connected: 0,
      total: 3,
    });
    expect(queueView(ids, status(["a"], ids))).toMatchObject({ currentId: "b", connected: 1 });
    const done = queueView(ids, status(ids, ids));
    expect(done).toMatchObject({ currentId: null, connected: 3, done: true });
  });

  it("pular manda o chip para o fim; com um só pendente não faz nada", () => {
    const ids = ["a", "b", "c"];
    expect(skipCurrent(ids, status([], ids))).toEqual(["b", "c", "a"]);
    expect(skipCurrent(["b", "c", "a"], status(["b", "c"], ids))).toEqual(["b", "c", "a"]);
  });

  it("o chip pulado volta quando os outros terminam", () => {
    const ids = skipCurrent(["a", "b"], status([], ["a", "b"]));
    expect(queueView(ids, status(["b"], ["a", "b"])).currentId).toBe("a");
  });
});

describe("quem entra em cada ação em massa", () => {
  it("separa produto, aquecer, liberar e conectar só entre os elegíveis", () => {
    const views = [
      view("novo", { state: "ready", actions: ["warm", "retire"] }),
      view("pronto", { state: "warming", actions: ["release", "retire"] }),
      view("cedo", { state: "warming", actions: ["release", "retire"] }),
      view("off", { state: "disconnected", actions: ["reconnect", "retire"] }),
      view("vende", { state: "selling", actions: ["retire"] }),
      view("velho", { state: "retired", actions: [] }),
    ];
    const warmup = warmupOf([
      { id: "pronto" },
      { id: "cedo", state: { ready: false, daysInWarmup: 2 } },
    ]);
    const out = bulkEligibility({
      views,
      warmup,
      deviceProducts: { vende: "MOBIMEDICAL", novo: null },
    });
    expect(out.warm).toEqual(["novo"]);
    expect(out.release).toEqual(["pronto"]);
    expect(out.connect).toEqual(["off"]);
    expect(out.product).toEqual(["novo", "pronto", "cedo", "off"]);
  });

  it("não libera chip com aquecimento sem confirmação", () => {
    const warmup = warmupOf([
      { id: "a", state: { stale: true } },
      { id: "b", state: { status: "unknown" } },
    ]);
    const views = [
      view("a", { state: "warming", actions: ["release"] }),
      view("b", { state: "warming", actions: ["release"] }),
    ];
    expect(bulkEligibility({ views, warmup, deviceProducts: {} }).release).toEqual([]);
  });

  it("resume o resultado em português", () => {
    expect(bulkSummary("liberados", { ok: ["a", "b"], failed: [] })).toBe("2 chips liberados.");
    expect(
      bulkSummary("liberados", { ok: [], failed: [{ deviceId: "a", name: "A", reason: "x" }] }),
    ).toContain("Nenhum chip");
    expect(
      bulkSummary("liberados", { ok: ["a"], failed: [{ deviceId: "b", name: "B", reason: "x" }] }),
    ).toBe("1 chips liberados; 1 não puderam ser concluídos.");
  });
});

describe("criar em lote", () => {
  const sleep = vi.fn(async () => undefined);
  const created = (id: string) => ({ data: { device: { id } }, error: null });

  it("cria uma por vez, com intervalo, e atribui o produto", async () => {
    supabaseMocks.invoke.mockImplementation(
      async (_fn: string, { body }: { body: { name: string } }) => created(`id-${body.name}`),
    );
    supabaseMocks.rpc.mockResolvedValue({ error: null });
    const progress = vi.fn();
    const result = await createChipsInBatch({
      names: ["Chip1", "Chip2", "Chip3"],
      empresaId: "emp",
      assignProduct: true,
      pace: 1000,
      sleep,
      onProgress: progress,
    });
    expect(result.created.map((item) => item.name)).toEqual(["Chip1", "Chip2", "Chip3"]);
    expect(supabaseMocks.invoke).toHaveBeenCalledWith("device-create-instance", {
      body: { provider: "uazapi", name: "Chip1", empresa_id: "emp" },
    });
    expect(supabaseMocks.rpc).toHaveBeenCalledWith("eva_set_device_product", {
      p_device_id: "id-Chip1",
      p_empresa_id: "emp",
      p_product_key: "MOBIMEDICAL",
    });
    // Intervalo entre as criações, nunca depois da última.
    expect(sleep).toHaveBeenCalledTimes(2);
    expect(sleep).toHaveBeenCalledWith(1000);
    expect(progress).toHaveBeenLastCalledWith(3, 3, "");
  });

  it("para no limite do servidor (429) e devolve o que falta", async () => {
    supabaseMocks.invoke
      .mockResolvedValueOnce(created("a"))
      .mockResolvedValueOnce(created("b"))
      .mockResolvedValueOnce({ data: null, error: httpError(429) });
    const result = await createChipsInBatch({
      names: ["A", "B", "C", "D"],
      empresaId: "emp",
      assignProduct: false,
      sleep,
    });
    expect(result.paused).toBe(true);
    expect(result.created).toHaveLength(2);
    expect(result.remaining).toEqual(["C", "D"]);
    expect(supabaseMocks.rpc).not.toHaveBeenCalled();
  });

  it("uma falha não derruba o lote e o motivo vem em português", async () => {
    supabaseMocks.invoke
      .mockResolvedValueOnce({
        data: null,
        error: httpError(409, { error: "Já existe uma instância com esse nome." }),
      })
      .mockResolvedValueOnce(created("b"));
    const result = await createChipsInBatch({
      names: ["A", "B"],
      empresaId: "emp",
      assignProduct: false,
      sleep,
    });
    expect(result.failed).toEqual([
      { name: "A", reason: "Já existe uma instância com esse nome." },
    ]);
    expect(result.created).toEqual([{ id: "b", name: "B" }]);
  });

  it("falha na atribuição não perde o chip criado", async () => {
    supabaseMocks.invoke.mockResolvedValue(created("a"));
    supabaseMocks.rpc.mockResolvedValue({ error: { message: "forbidden" } });
    const result = await createChipsInBatch({
      names: ["A"],
      empresaId: "emp",
      assignProduct: true,
      sleep,
    });
    expect(result.created).toHaveLength(1);
    expect(result.productFailed).toEqual(["A"]);
  });

  it("o dono pode parar o lote", async () => {
    supabaseMocks.invoke.mockResolvedValue(created("a"));
    let calls = 0;
    const result = await createChipsInBatch({
      names: ["A", "B", "C"],
      empresaId: "emp",
      assignProduct: false,
      sleep,
      shouldStop: () => calls++ >= 1,
    });
    expect(result.stopped).toBe(true);
    expect(result.created).toHaveLength(1);
    expect(result.remaining).toEqual(["B", "C"]);
  });
});

describe("aquecimento e liberação em lote", () => {
  const ids = (n: number) => Array.from({ length: n }, (_, index) => `d${index}`);
  const okItem = (deviceId: string) => ({
    deviceId,
    ok: true as const,
    automind: {
      operation: "enroll" as const,
      called: true,
      status: "enrolled" as const,
      code: null,
    },
  });

  it("envia 20 por chamada", async () => {
    supabaseMocks.invoke.mockImplementation(
      async (_fn: string, { body }: { body: { deviceIds: string[] } }) => ({
        data: { results: body.deviceIds.map(okItem) },
        error: null,
      }),
    );
    const out = await enrollManyChips("emp", ids(45));
    expect(out).toHaveLength(45);
    const sizes = supabaseMocks.invoke.mock.calls.map(([, { body }]) => body.deviceIds.length);
    expect(sizes).toEqual([20, 20, 5]);
    expect(supabaseMocks.invoke.mock.calls[0][1].body.action).toBe("enroll_many");
  });

  it("servidor sem o lote (400): cai para um chip por vez", async () => {
    supabaseMocks.invoke.mockResolvedValue({ data: null, error: httpError(400) });
    warmupMocks.enrollChipInAutomind.mockImplementation(async (_e: string, deviceId: string) => ({
      automind: okItem(deviceId).automind,
    }));
    const out = await enrollManyChips("emp", ["a", "b"]);
    expect(out.map((item) => item.ok)).toEqual([true, true]);
    expect(warmupMocks.enrollChipInAutomind).toHaveBeenCalledTimes(2);
  });

  it("aquecer todos: inscreve no grupo só quem não está e conta recusas", async () => {
    warmupMocks.setWarmupPool.mockResolvedValue({});
    supabaseMocks.invoke.mockResolvedValue({
      data: {
        results: [
          okItem("novo"),
          { deviceId: "membro", ok: false, code: "automind_enroll_refused" },
        ],
      },
      error: null,
    });
    const warmup = warmupOf([{ id: "membro", state: { status: "none", ready: false } }]);
    const result = await warmChips({
      empresaId: "emp",
      views: [view("novo"), view("membro")],
      warmup,
    });
    expect(warmupMocks.setWarmupPool).toHaveBeenCalledTimes(1);
    expect(warmupMocks.setWarmupPool.mock.calls[0][0]).toMatchObject({
      deviceId: "novo",
      active: true,
    });
    expect(result.ok).toEqual(["novo"]);
    expect(result.failed.map((item) => item.deviceId)).toEqual(["membro"]);
  });

  it("liberar todos usa a mesma regra do botão individual e segue após uma falha", async () => {
    warmupMocks.releaseChipForSales
      .mockResolvedValueOnce({})
      .mockRejectedValueOnce(new Error("Não foi possível liberar o chip."))
      .mockResolvedValueOnce({});
    const warmup = warmupOf([{ id: "a" }, { id: "b" }, { id: "c" }]);
    const views = ["a", "b", "c"].map((id) => view(id, { state: "warming", actions: ["release"] }));
    const result = await releaseChipsForSales({ empresaId: "emp", views, warmup, pool: null });
    expect(result.ok).toHaveLength(2);
    expect(result.failed).toHaveLength(1);
    expect(result.failed[0].reason).toBe("Não foi possível liberar o chip.");
  });

  it("atribuir produto: conta o que falhou", async () => {
    supabaseMocks.rpc
      .mockResolvedValueOnce({ error: null })
      .mockResolvedValueOnce({ error: { message: "Active device assignment not found" } });
    const result = await assignProductToChips({
      empresaId: "emp",
      targets: [
        { deviceId: "a", name: "A" },
        { deviceId: "b", name: "B" },
      ],
    });
    expect(result.ok).toHaveLength(1);
    expect(result.failed[0].reason).toBe("Não foi possível atribuir este chip agora.");
  });

  it("mapPool respeita o limite de simultâneos", async () => {
    let running = 0;
    let peak = 0;
    await mapPool(ids(10), 3, async () => {
      running += 1;
      peak = Math.max(peak, running);
      await new Promise((resolve) => setTimeout(resolve, 2));
      running -= 1;
    });
    expect(peak).toBeLessThanOrEqual(3);
  });
});
