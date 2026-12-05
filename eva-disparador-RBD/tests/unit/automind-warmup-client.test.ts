import { describe, expect, it, vi } from "vitest";

vi.mock("@/integrations/supabase/client", () => ({
  supabase: { functions: { invoke: vi.fn() } },
}));

import {
  AUTOMIND_STATUS_LABELS,
  automindActions,
  automindResultMessage,
  readinessTone,
  warmupErrorMessage,
  type AutomindState,
  type WarmupOverview,
  type WarmupPoolMember,
} from "@/lib/eva/warmup-client";

const state = (patch: Partial<AutomindState> = {}): AutomindState => ({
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

const member = (patch: Partial<WarmupPoolMember> = {}, automind = state()): WarmupPoolMember => ({
  memberId: "m",
  deviceId: "d",
  deviceName: "Chip 41",
  persona: "Ana",
  active: true,
  status: "connected",
  phoneSuffix: "0001",
  provider: "uazapi",
  inSalesRotation: false,
  automind,
  ...patch,
});

const overview = (patch: Partial<WarmupOverview> = {}): WarmupOverview => ({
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

describe("warm-up dashboard (Automind)", () => {
  it("offers 'Aquecer com Automind' only to the owner, with the budget and the gate on", () => {
    expect(automindActions(member(), overview()).enroll).toBe(true);
    expect(automindActions(member(), overview({ ownerCanManage: false })).enroll).toBe(false);
    expect(automindActions(member(), overview({ enabled: false })).enroll).toBe(false);
    expect(automindActions(member(), overview({ automindEnabled: false })).enroll).toBe(false);
    expect(automindActions(member({ inSalesRotation: true }), overview()).enroll).toBe(false);
    expect(automindActions(member({ provider: "evolution" }), overview()).enroll).toBe(false);
  });

  it("an own chip enrolls without the Salvy budget, but never without the server flag", () => {
    const own = member({ salvyChip: false });
    expect(automindActions(own, overview({ enabled: false })).enroll).toBe(true);
    expect(automindActions(own, overview({ enabled: false, automindEnabled: false })).enroll).toBe(
      false,
    );
    expect(automindActions(member({ salvyChip: true }), overview({ enabled: false })).enroll).toBe(
      false,
    );
  });

  it("never offers a second enrollment for an enrolled or unknown chip", () => {
    for (const status of ["enrolled", "unknown", "enrolling", "removing"] as const) {
      expect(automindActions(member({}, state({ status })), overview()).enroll).toBe(false);
    }
    const unknown = automindActions(member({}, state({ status: "unknown" })), overview());
    expect(unknown).toMatchObject({ remove: true, resolve: true });
  });

  it("explains every Automind state and every outcome in plain words", () => {
    for (const status of [
      "none",
      "enrolling",
      "enrolled",
      "removing",
      "removed",
      "error",
      "unknown",
    ] as const)
      expect(AUTOMIND_STATUS_LABELS[status]).toBeTruthy();
    expect(
      automindResultMessage({
        operation: "enroll",
        called: true,
        status: "unknown",
        code: "raul_upstream_timeout",
      }),
    ).toContain("Confira o chip");
    expect(
      automindResultMessage({ operation: "enroll", called: false, status: "enrolled", code: null }),
    ).toContain("Nada foi enviado ao aquecimento");
    expect(readinessTone(state({ status: "unknown" }))).toBe("danger");
    expect(readinessTone(state({ status: "enrolled", ready: true }))).toBe("success");
  });

  it("reads the nested error codes of the Edge Function", () => {
    expect(
      warmupErrorMessage({ error: { code: "automind_enroll_refused_forbidden", message: "x" } }),
    ).toContain("O chip não pode aquecer agora");
    const disabled = warmupErrorMessage({ error: { code: "automind_warmup_disabled" } });
    expect(disabled).toContain("Ligue em Integrações");
    expect(disabled).not.toContain("AUTOMIND_WARMUP_ENABLED");
  });
});
