import { beforeEach, describe, expect, it, vi } from "vitest";

vi.mock("@/integrations/supabase/client", () => ({
  supabase: { functions: { invoke: vi.fn() }, rpc: vi.fn() },
}));

const warmupMocks = vi.hoisted(() => ({
  setWarmupPool: vi.fn(),
  enrollChipInAutomind: vi.fn(),
  releaseChipForSales: vi.fn(),
  resolveAutomindUnknown: vi.fn(),
}));
const poolMocks = vi.hoisted(() => ({ setChipPoolStage: vi.fn() }));

vi.mock("@/lib/eva/warmup-client", async (importOriginal) => ({
  ...(await importOriginal<typeof import("@/lib/eva/warmup-client")>()),
  ...warmupMocks,
}));
vi.mock("@/lib/eva/chip-pool-client", async (importOriginal) => ({
  ...(await importOriginal<typeof import("@/lib/eva/chip-pool-client")>()),
  ...poolMocks,
}));

import { runChipAction } from "@/lib/eva/chips-actions";
import {
  autoWarmupBadge,
  autoWarmupOn,
  buildChipViews,
  chipHealth,
  countChips,
  type ChipDeviceRow,
} from "@/lib/eva/chips-unified";
import type { ChipPoolChip, ChipPoolOverview, ChipPoolStage } from "@/lib/eva/chip-pool-client";
import type { AutomindState, WarmupOverview, WarmupPoolMember } from "@/lib/eva/warmup-client";

const NOW = Date.parse("2026-10-26T12:00:00Z");

const device = (id: string, patch: Partial<ChipDeviceRow> = {}): ChipDeviceRow => ({
  id,
  name: `Chip ${id}`,
  status: "connected",
  phone_number: "5541999990000",
  failure_streak: 0,
  circuit_open_until: null,
  ...patch,
});

const automind = (patch: Partial<AutomindState> = {}): AutomindState => ({
  status: "none",
  lastOperation: null,
  lastTrigger: null,
  errorCode: null,
  enrolledAt: null,
  removedAt: null,
  stale: false,
  daysInWarmup: 0,
  requiredDays: 7,
  released: false,
  score: 40,
  ready: false,
  connected: true,
  healthScore: 1,
  failureStreak: 0,
  ...patch,
});

const member = (
  deviceId: string,
  state: Partial<AutomindState> = {},
  patch: Partial<WarmupPoolMember> = {},
): WarmupPoolMember => ({
  memberId: `m-${deviceId}`,
  deviceId,
  deviceName: `Chip ${deviceId}`,
  persona: "Ana",
  active: true,
  status: "connected",
  phoneSuffix: "0000",
  provider: "uazapi",
  inSalesRotation: false,
  automind: automind(state),
  ...patch,
});

const warmupOf = (patch: Partial<WarmupOverview> = {}): WarmupOverview => ({
  mechanism: "automind",
  enabled: true,
  requiredDays: 7,
  budgetConfigured: true,
  ownerCanManage: true,
  pool: [],
  candidates: [],
  automindEnabled: true,
  automindGate: null,
  ...patch,
});

const chip = (deviceId: string, stage: ChipPoolStage | null): ChipPoolChip => ({
  deviceId,
  name: `Chip ${deviceId}`,
  phoneNumber: null,
  status: "connected",
  capacity: stage
    ? {
        inPool: true,
        stage,
        limit: 200,
        connected: true,
        used: { total: 12, otp: 1, reply: 6, blast: 5 },
      }
    : { inPool: false },
});

const poolOf = (chips: ChipPoolChip[], ownerCanManage = true): ChipPoolOverview => ({
  empresaId: "e",
  enabled: true,
  ownerCanManage,
  settings: {} as ChipPoolOverview["settings"],
  chips,
});

const one = (input: Parameters<typeof buildChipViews>[0]) =>
  buildChipViews({ now: NOW, ...input })[0];

describe("estado de cada chip", () => {
  it("chip conectado em uso é Conectado e vendendo, com o uso do dia", () => {
    const view = one({
      devices: [device("a")],
      warmup: warmupOf(),
      pool: poolOf([chip("a", "ativo")]),
    });
    expect(view.state).toBe("selling");
    expect(view.stateLabel).toBe("Conectado e vendendo");
    expect(view.usage).toBe("Hoje: 12 de 200 mensagens");
    expect(view.role).toContain("Atendimento");
    expect(view.actions).toEqual(["retire"]);
  });

  it("chip em rampa vende com volume reduzido", () => {
    const view = one({
      devices: [device("a")],
      warmup: warmupOf(),
      pool: poolOf([chip("a", "rampa")]),
    });
    expect(view.state).toBe("selling");
    expect(view.role).toContain("volume reduzido");
  });

  it("aquecendo mostra o dia X de 7 e só oferece liberar e aposentar", () => {
    const view = one({
      devices: [device("a")],
      warmup: warmupOf({ pool: [member("a", { status: "enrolled", daysInWarmup: 2 })] }),
      pool: poolOf([chip("a", "aquecimento")]),
    });
    expect(view.state).toBe("warming");
    expect(view.stateLabel).toBe("Aquecendo — dia 3 de 7");
    expect(view.progress).toBe("Dia 3 de 7");
    expect(view.actions).toEqual(["release", "retire"]);
    expect(view.role).toContain("não fala com clientes");
  });

  it("o dia nunca passa do total", () => {
    const view = one({
      devices: [device("a")],
      warmup: warmupOf({ pool: [member("a", { status: "enrolled", daysInWarmup: 9 })] }),
      pool: null,
    });
    expect(view.progress).toBe("Dia 7 de 7");
  });

  it("aquecimento sem resposta pede conferência", () => {
    const view = one({
      devices: [device("a")],
      warmup: warmupOf({ pool: [member("a", { status: "unknown" })] }),
      pool: null,
    });
    expect(view.state).toBe("warming");
    expect(view.actions).toEqual(["release", "resolve", "retire"]);
    expect(view.note).toContain("não confirmou");
  });

  it("desconectado oferece reconectar com QR, mesmo aquecendo", () => {
    const view = one({
      devices: [device("a", { status: "disconnected" })],
      warmup: warmupOf({ pool: [member("a", { status: "enrolled" })] }),
      pool: null,
    });
    expect(view.state).toBe("disconnected");
    expect(view.stateLabel).toBe("Desconectado — reconectar");
    expect(view.actions).toEqual(["reconnect", "retire"]);
    expect(view.health).toEqual({ label: "Sem conexão", tone: "danger" });
  });

  it("quarentena e aposentado têm estado próprio", () => {
    const quarantine = one({
      devices: [device("a")],
      warmup: warmupOf(),
      pool: poolOf([chip("a", "quarentena")]),
    });
    expect(quarantine.state).toBe("quarantine");
    expect(quarantine.stateLabel).toBe("Em quarentena");
    expect(quarantine.actions).toEqual(["release", "retire"]);

    const retired = one({
      devices: [device("a")],
      warmup: warmupOf(),
      pool: poolOf([chip("a", "aposentado")]),
    });
    expect(retired.state).toBe("retired");
    expect(retired.stateLabel).toBe("Aposentado");
    expect(retired.actions).toEqual([]);

    const leftWarmup = one({
      devices: [device("a")],
      warmup: warmupOf({ pool: [member("a", {}, { active: false })] }),
      pool: null,
    });
    expect(leftWarmup.state).toBe("retired");
  });

  it("chip novo e conectado fica pronto para aquecer; sem o aquecimento ligado, só avisa", () => {
    const candidates = [{ deviceId: "a", name: "Chip a", status: "connected", phoneSuffix: "0" }];
    const on = one({ devices: [device("a")], warmup: warmupOf({ candidates }), pool: null });
    expect(on.state).toBe("ready");
    expect(on.actions).toEqual(["warm", "retire"]);

    const off = one({
      devices: [device("a")],
      warmup: warmupOf({ candidates, automindEnabled: false }),
      pool: null,
    });
    expect(off.actions).toEqual(["retire"]);
    expect(off.note).toContain("Integrações");
  });

  it("chip com agente ativo não oferece Aquecer e mostra 'Em uso por agente'", () => {
    const candidates = [
      {
        deviceId: "a",
        name: "Chip a",
        status: "connected",
        phoneSuffix: "4160",
        inSalesRotation: true,
      },
    ];
    const view = one({ devices: [device("a")], warmup: warmupOf({ candidates }), pool: null });
    expect(view.state).toBe("selling");
    expect(view.stateLabel).toBe("Em uso por agente");
    expect(view.note).toContain("Em uso por agente");
    expect(view.actions).not.toContain("warm");
    expect(view.actions).toEqual(["retire"]);

    const asMember = one({
      devices: [device("a")],
      warmup: warmupOf({ pool: [member("a", {}, { inSalesRotation: true })] }),
      pool: null,
    });
    expect(asMember.stateLabel).toBe("Em uso por agente");
    expect(asMember.actions).not.toContain("warm");
  });

  it("quem não gerencia só vê: sem nenhuma ação, a não ser reconectar", () => {
    const candidates = [{ deviceId: "a", name: "Chip a", status: "connected", phoneSuffix: "0" }];
    const view = one({
      devices: [device("a")],
      warmup: warmupOf({ candidates, ownerCanManage: false }),
      pool: poolOf([], false),
    });
    expect(view.actions).toEqual([]);
    const all = buildChipViews({
      now: NOW,
      devices: [device("b", { status: "disconnected" })],
      warmup: warmupOf({ ownerCanManage: false }),
      pool: poolOf([], false),
    });
    expect(all[0].actions).toEqual(["reconnect"]);
  });

  it("sem os dados do aquecimento, a lista continua e chip conectado conta como vendendo", () => {
    const view = one({ devices: [device("a")], warmup: null, pool: null });
    expect(view.state).toBe("selling");
    expect(view.actions).toEqual([]);
  });

  it("ordena quem precisa de atenção primeiro e conta por estado", () => {
    const views = buildChipViews({
      now: NOW,
      devices: [device("ok"), device("off", { status: "disconnected" }), device("q")],
      warmup: warmupOf(),
      pool: poolOf([chip("q", "quarentena")]),
    });
    expect(views.map((view) => view.deviceId)).toEqual(["off", "q", "ok"]);
    expect(countChips(views)).toMatchObject({ total: 3, selling: 1, attention: 2 });
  });
});

describe("saúde do chip", () => {
  it("separa saudável, instável e pausado", () => {
    expect(chipHealth(device("a"), NOW).label).toBe("Saudável");
    expect(chipHealth(device("a", { failure_streak: 1 }), NOW).tone).toBe("warning");
    expect(chipHealth(device("a", { failure_streak: 4 }), NOW).label).toContain("4 falhas");
    expect(
      chipHealth(device("a", { circuit_open_until: "2026-10-26T13:00:00Z" }), NOW).label,
    ).toContain("Pausado");
  });
});

describe("selo do aquecimento automático", () => {
  it("vira um selo só, sem nome de variável do servidor", () => {
    expect(autoWarmupBadge(null)).toBeNull();
    expect(autoWarmupBadge(warmupOf())).toEqual({
      on: true,
      label: "Aquecimento automático: ligado",
    });
    const off = autoWarmupBadge(
      warmupOf({ enabled: false, automindGate: "automind_warmup_disabled" }),
    );
    expect(off).toEqual({
      on: false,
      label: "Aquecimento automático: desligado — ligar em Integrações",
    });
    expect(off?.label).not.toMatch(/AUTOMIND|_ENABLED/);
  });

  it("chip próprio liga o selo sem orçamento da Salvy e não fala de orçamento", () => {
    const own = member("own", {}, { salvyChip: false });
    expect(autoWarmupBadge(warmupOf({ enabled: false, pool: [own] }))).toEqual({
      on: true,
      label: "Aquecimento automático: ligado",
    });
    const waiting = autoWarmupBadge(
      warmupOf({ enabled: false, automindEnabled: false, pool: [own] }),
    );
    expect(waiting?.on).toBe(false);
    expect(waiting?.label).toBe("Aquecimento automático: aguardando liberação do servidor");
    expect(waiting?.label).not.toMatch(/orçamento|AUTOMIND|_ENABLED/i);
  });

  it("chip da Salvy com orçamento desligado continua desligado", () => {
    const salvy = member("sal", {}, { salvyChip: true });
    expect(autoWarmupBadge(warmupOf({ enabled: false, pool: [salvy] }))?.on).toBe(false);
    expect(autoWarmupOn(warmupOf({ enabled: false }), false)).toBe(false);
    expect(autoWarmupOn(warmupOf({ enabled: false }), true)).toBe(true);
  });
});

describe("ações da tela Chips", () => {
  beforeEach(() => {
    vi.clearAllMocks();
    warmupMocks.enrollChipInAutomind.mockResolvedValue({
      automind: { operation: "enroll", called: true, status: "enrolled", code: null },
    });
    warmupMocks.setWarmupPool.mockResolvedValue({ member: {}, automind: null });
    warmupMocks.releaseChipForSales.mockResolvedValue({});
    warmupMocks.resolveAutomindUnknown.mockResolvedValue({});
    poolMocks.setChipPoolStage.mockResolvedValue({});
  });

  const base = (id: string, warmup: WarmupOverview, pool: ChipPoolOverview | null = null) => {
    const view = buildChipViews({ now: NOW, devices: [device(id)], warmup, pool })[0];
    return { view, empresaId: "emp", warmup, pool };
  };

  it("aquecer chip novo põe no grupo de aquecimento sozinho e depois inscreve", async () => {
    const warmup = warmupOf({
      candidates: [{ deviceId: "a", name: "Chip a", status: "connected", phoneSuffix: "0" }],
    });
    const message = await runChipAction({ action: "warm", ...base("a", warmup) });
    expect(warmupMocks.setWarmupPool).toHaveBeenCalledWith(
      expect.objectContaining({ deviceId: "a", active: true, personaName: "Chip a" }),
    );
    expect(warmupMocks.enrollChipInAutomind).toHaveBeenCalledWith("emp", "a");
    expect(message).toContain("aquecendo");
  });

  it("liberar quem aquece usa o aquecimento; liberar da quarentena usa a rampa", async () => {
    const warming = warmupOf({ pool: [member("a", { status: "enrolled" })] });
    await runChipAction({ action: "release", ...base("a", warming), note: "ok" });
    expect(warmupMocks.releaseChipForSales).toHaveBeenCalledWith(
      expect.objectContaining({ deviceId: "a", released: true, reason: "ok" }),
    );

    await runChipAction({
      action: "release",
      ...base("q", warmupOf(), poolOf([chip("q", "quarentena")])),
    });
    expect(poolMocks.setChipPoolStage).toHaveBeenCalledWith(
      expect.objectContaining({ deviceId: "q", stage: "rampa" }),
    );
  });

  it("aposentar tira do aquecimento e passa o chip para aposentado", async () => {
    const warmup = warmupOf({ pool: [member("a", { status: "enrolled" })] });
    await runChipAction({
      action: "retire",
      ...base("a", warmup, poolOf([chip("a", "aquecimento")])),
    });
    expect(warmupMocks.setWarmupPool).toHaveBeenCalledWith(
      expect.objectContaining({ deviceId: "a", active: false }),
    );
    expect(poolMocks.setChipPoolStage).toHaveBeenCalledWith(
      expect.objectContaining({ deviceId: "a", stage: "aposentado" }),
    );
  });

  it("registrar conferência exige dizer se o chip está aquecendo", async () => {
    const warmup = warmupOf({ pool: [member("a", { status: "unknown" })] });
    await expect(
      runChipAction({ action: "resolve", ...base("a", warmup), note: "x" }),
    ).rejects.toThrow("Diga se o chip está aquecendo");
    await runChipAction({ action: "resolve", ...base("a", warmup), note: "x", inWarmup: false });
    expect(warmupMocks.resolveAutomindUnknown).toHaveBeenCalledWith(
      expect.objectContaining({ status: "removed", reason: "x" }),
    );
  });
});
