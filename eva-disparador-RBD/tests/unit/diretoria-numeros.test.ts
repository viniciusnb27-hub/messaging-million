import { describe, expect, it } from "vitest";
import { parseCockpitSnapshot, ratePercent } from "@/lib/eva/cockpit";
import { parseDiretoriaAtencao } from "@/lib/eva/diretoria-atencao";
import { isDeviceOperating, summarizeDevices, type DeviceRow } from "@/lib/eva/device-summary";
import { periodRange } from "@/lib/eva/period-range";
import { sanitizeSearch } from "@/lib/eva/postgrest-search";
import {
  chipStatusLabel,
  parseSystemHealth,
  schedulerStatus,
  type SchedulerLease,
} from "@/lib/eva/system-health";
import { formatGoalKey } from "@/lib/eva/v11/goals";

const NOW = Date.parse("2026-10-25T12:00:00Z");
const device = (over: Partial<DeviceRow>): DeviceRow => ({
  id: "d",
  status: "connected",
  failure_streak: 0,
  circuit_open_until: null,
  ...over,
});

describe("chips: uma conta só para Cockpit, Visão geral e Sistema EVA", () => {
  it("conectado exige status connected e circuito fechado", () => {
    expect(isDeviceOperating(device({}), NOW)).toBe(true);
    expect(isDeviceOperating(device({ status: "disconnected" }), NOW)).toBe(false);
    expect(isDeviceOperating(device({ status: "error" }), NOW)).toBe(false);
    expect(isDeviceOperating(device({ circuit_open_until: "2026-10-25T13:00:00Z" }), NOW)).toBe(
      false,
    );
    expect(isDeviceOperating(device({ circuit_open_until: "2026-10-25T11:00:00Z" }), NOW)).toBe(
      true,
    );
  });

  it("reproduz o caso de produção: 1 conectado e 6 fora do ar entre 7 da empresa", () => {
    const rows = [
      device({ id: "a" }),
      ...Array.from({ length: 6 }, (_, i) =>
        device({ id: `x${i}`, status: "disconnected", failure_streak: 2 }),
      ),
    ];
    expect(summarizeDevices(rows, NOW)).toEqual({ total: 7, connected: 1, down: 6 });
  });
});

describe("Cockpit: base da inadimplência", () => {
  it("lê o faturado até hoje e já não traz o aquecendo de chip_warmups", () => {
    const snapshot = parseCockpitSnapshot({
      delinquency: {
        overdue_count: 2,
        overdue_cents: 3000,
        billed_month_cents: 500,
        billed_to_date_cents: 12000,
      },
      chips: { healthy: 1, down: 6, total: 7 },
    });
    expect(snapshot.delinquency.billedToDateCents).toBe(12000);
    expect(snapshot.chips).toEqual({ healthy: 1, down: 6, total: 7 });
    // Antes: 3000 / 500 = 600% do mês. Agora: 3000 / 12000 = 25% do já vencido.
    expect(
      ratePercent(snapshot.delinquency.overdueCents, snapshot.delinquency.billedToDateCents),
    ).toBe(25);
  });
});

describe("contagens de atenção da Diretoria", () => {
  it("devolve zeros quando a RPC vem vazia", () => {
    const atencao = parseDiretoriaAtencao(null);
    expect(atencao.courtesy).toEqual({ active: 0, ending7d: 0, paidExternally: 0, alertsOpen: 0 });
    expect(atencao.overdue.graceDays).toBe(10);
    expect(atencao.chips.warming).toBe(0);
  });

  it("mapeia cortesia, degustação, carência, nota fiscal e chips", () => {
    const atencao = parseDiretoriaAtencao({
      courtesy: { active: 32, ending_7d: 5, paid_externally: 2, alerts_open: 5 },
      trial: { active: 3, waiting_portal: 1, identity_review: 1 },
      overdue: { grace_days: 7, in_grace: 4, suspended: 2 },
      nfse: { error: 1, pending: 2, issued_month: "9" },
      chips: { warming: 2, active: 3, quarantine: 1 },
      data_quality_open: 6,
    });
    expect(atencao.courtesy.ending7d).toBe(5);
    expect(atencao.trial.waitingPortal).toBe(1);
    expect(atencao.overdue).toEqual({ graceDays: 7, inGrace: 4, suspended: 2 });
    expect(atencao.nfse.issuedMonth).toBe(9);
    expect(atencao.chips.warming).toBe(2);
    expect(atencao.dataQualityOpen).toBe(6);
  });
});

describe("Saúde dos sistemas", () => {
  const lease = (ageSeconds: number | null): SchedulerLease => ({
    job: "j",
    lockedUntil: null,
    updatedAt: null,
    ageSeconds,
  });

  it("agendador só é Normal com reserva recente; rotina antiga não prova nada", () => {
    expect(schedulerStatus([])).toBe("unknown");
    expect(schedulerStatus([lease(8_974_237)])).toBe("unknown");
    expect(schedulerStatus([lease(8_974_237), lease(120)])).toBe("ok");
  });

  it("lê quantos chips estão sem empresa", () => {
    const snapshot = parseSystemHealth({
      chips: {
        total: 9,
        connected: 1,
        failing: 8,
        unassigned: 2,
        devices: [{ id: "a", unassigned: true }],
      },
    });
    expect(snapshot.chips.unassigned).toBe(2);
    expect(snapshot.chips.devices[0]?.unassigned).toBe(true);
  });

  it("mostra o estado do chip em português", () => {
    expect(chipStatusLabel("connected")).toBe("Conectado");
    expect(chipStatusLabel("disconnected")).toBe("Desconectado");
    expect(chipStatusLabel("algo-novo")).toBe("Sem leitura");
  });
});

describe("Metas e Logs", () => {
  it("nomeia o indicador de meta em português", () => {
    expect(formatGoalKey("new_paid_mrr")).toBe("Receita recorrente nova (paga)");
    expect(formatGoalKey("calls_made")).toBe("Calls Made");
  });

  it("a busca dos logs não deixa vírgula, parêntese nem curinga entrar no filtro", () => {
    expect(sanitizeSearch("  Maria, (silva)%  ")).toBe("Maria silva");
    expect(sanitizeSearch("5541 99999-0001")).toBe("5541 99999-0001");
    expect(sanitizeSearch("a".repeat(100))).toHaveLength(60);
  });

  it("os períodos padrão cobrem o mês anterior inteiro e 'todo' não limita", () => {
    const now = new Date("2026-10-25T15:00:00");
    const previous = periodRange("mes_anterior", now);
    expect(previous.start?.getMonth()).toBe(8);
    expect(previous.end?.getDate()).toBe(30);
    expect(periodRange("todo", now)).toEqual({ start: null, end: null });
    expect(periodRange("7d", now).start?.getDate()).toBe(19);
  });
});
