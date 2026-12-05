import fs from "node:fs";
import path from "node:path";
import { describe, expect, it } from "vitest";
import {
  chipStatus,
  clinicalSyncSummary,
  failureListStatus,
  integrationsStatus,
  failuresStatus,
  formatAge,
  parseSystemFailures,
  parseSystemHealth,
  probeApp,
  releaseMismatch,
  SYSTEM_HEALTH_APPS,
  worstStatus,
  type ChipHealth,
} from "@/lib/eva/system-health";
import { C_LEVEL_SPACES } from "@/lib/eva/c-level-spaces";

const SHA = "3b1707a3bb9596e36620ff64bb18a63c8bb5a9ed";
const crm = SYSTEM_HEALTH_APPS.find((app) => app.key === "crm")!;

describe("probeApp", () => {
  it("reads the release header of a healthy app", async () => {
    let clock = 0;
    const fetcher = (async () =>
      new Response("{}", {
        status: 200,
        headers: { "x-eva-release": SHA.toUpperCase() },
      })) as typeof fetch;
    const probe = await probeApp(crm, fetcher, 4_000, () => (clock += 25));
    expect(probe).toEqual({
      key: "crm",
      status: "ok",
      httpStatus: 200,
      release: SHA,
      latencyMs: 25,
      error: null,
    });
  });

  it("marks a failing readiness check as critical", async () => {
    const fetcher = (async () => new Response("{}", { status: 503 })) as typeof fetch;
    const probe = await probeApp(crm, fetcher);
    expect(probe.status).toBe("critical");
    expect(probe.error).toBe("HTTP 503");
    expect(probe.release).toBeNull();
  });

  it("marks a network failure as critical", async () => {
    const fetcher = (async () => {
      throw new TypeError("Failed to fetch");
    }) as typeof fetch;
    expect(await probeApp(crm, fetcher)).toMatchObject({
      status: "critical",
      error: "Failed to fetch",
    });
  });

  it("never calls the network for a product without a published endpoint", async () => {
    const future = SYSTEM_HEALTH_APPS.find((app) => app.key === "gestorflow")!;
    const fetcher = (async () => {
      throw new Error("must not be called");
    }) as typeof fetch;
    expect((await probeApp(future, fetcher)).status).toBe("unknown");
  });
});

describe("parseSystemHealth", () => {
  it("normalizes the RPC snapshot and tolerates missing parts", () => {
    const parsed = parseSystemHealth({
      generatedAt: "2026-10-22T10:00:00Z",
      queues: [
        {
          key: "agent_message_jobs",
          label: "Respostas",
          worker: "process-message-worker",
          pending: "3",
          stale: 1,
          escalated: 0,
          oldestAgeSeconds: 420,
          thresholdSeconds: 300,
          status: "attention",
        },
      ],
      chips: {
        total: 2,
        devices: [{ id: "d1", name: "Chip 1", status: "connected", sentToday: 10 }],
      },
      alerts: { flag: "eva.system_health_alerts", enabled: false },
    });
    expect(parsed.queues[0]).toMatchObject({ pending: 3, stale: 1, status: "attention" });
    expect(parsed.chips.devices[0].dailyLimit).toBe(200);
    expect(parsed.scheduler.leases).toEqual([]);
    expect(parsed.alerts.enabled).toBe(false);
    expect(parseSystemHealth(null).queues).toEqual([]);
  });

  it("keeps an unknown queue status as unknown", () => {
    expect(parseSystemHealth({ queues: [{ key: "x", status: "weird" }] }).queues[0].status).toBe(
      "unknown",
    );
  });
});

describe("status rules", () => {
  const chip = (overrides: Partial<ChipHealth> = {}): ChipHealth => ({
    id: "d1",
    name: "Chip",
    status: "connected",
    sentToday: 10,
    dailyLimit: 200,
    failureStreak: 0,
    circuitOpen: false,
    lastHealthCheckAt: null,
    ...overrides,
  });

  it("classifies chips by connection, failures and the daily cap", () => {
    expect(chipStatus(chip())).toBe("ok");
    expect(chipStatus(chip({ sentToday: 180 }))).toBe("attention");
    expect(chipStatus(chip({ status: "disconnected" }))).toBe("attention");
    expect(chipStatus(chip({ circuitOpen: true }))).toBe("critical");
  });

  it("lets the worst status win", () => {
    expect(worstStatus(["ok", "attention"])).toBe("attention");
    expect(worstStatus(["ok", "critical", "attention"])).toBe("critical");
    expect(worstStatus(["unknown", "ok"])).toBe("ok");
    expect(worstStatus([])).toBe("unknown");
  });

  it("flags different releases between CRM and portal", () => {
    const base = { status: "ok" as const, httpStatus: 200, latencyMs: 1, error: null };
    expect(
      releaseMismatch([
        { ...base, key: "crm", release: SHA },
        { ...base, key: "portal", release: SHA },
      ]),
    ).toBe(false);
    expect(
      releaseMismatch([
        { ...base, key: "crm", release: SHA },
        { ...base, key: "portal", release: "a".repeat(40) },
      ]),
    ).toBe(true);
  });

  it("formats ages in plain units", () => {
    expect(formatAge(null)).toBe("—");
    expect(formatAge(42)).toBe("42 s");
    expect(formatAge(420)).toBe("7 min");
    expect(formatAge(7200)).toBe("2 h");
  });
});

describe("parseSystemFailures", () => {
  it("reads the 24 h failure signals defensively and flags critical items", () => {
    const snapshot = parseSystemFailures({
      generatedAt: "2026-10-24T20:00:00Z",
      failures: {
        totals: { total: 7, serverErrors: 3, distinctReasons: 2 },
        top: [
          {
            function: "asaas-webhook",
            event: "asaas_webhook_receipt_unavailable",
            reasonCode: "pgrst301",
            httpStatus: 503,
            occurrences: 3,
          },
        ],
      },
      asaasWebhook: { serverErrors24h: 3, clientErrors24h: 1, serverErrorsLastHour: 3 },
      chips: { inScope: 2, connected: 1, disconnected: 1, devices: [{ id: "d", name: "Chip 1" }] },
      clinicalSync: { unknown: "2", escalated: 0 },
      critical: [{ key: "asaas_webhook:5xx", label: "Webhook do Asaas" }],
      alerts: { enabled: false, open: [] },
    });
    expect(snapshot.top[0]).toMatchObject({ fn: "asaas-webhook", httpStatus: 503 });
    expect(snapshot.clinicalSync.unknown).toBe(2);
    expect(snapshot.chips.devices[0].status).toBe("");
    expect(failuresStatus(snapshot)).toBe("critical");
    expect(failuresStatus(parseSystemFailures({}))).toBe("ok");
    expect(failuresStatus(parseSystemFailures({ chips: { disconnected: 1 } }))).toBe("attention");
  });
});

describe("cartões de falhas", () => {
  it("fila crítica não acende o selo de falhas quando há 0 falhas", () => {
    const snap = parseSystemFailures({
      critical: [{ key: "queue:asaas_event_inbox", label: "Pagamentos do Asaas sem processar" }],
    });
    expect(failuresStatus(snap)).toBe("critical");
    expect(failureListStatus(snap)).toBe("ok");
    expect(integrationsStatus(snap)).toBe("ok");
  });

  it("5xx vira atenção; função quente vira crítico", () => {
    expect(
      failureListStatus(
        parseSystemFailures({ failures: { totals: { total: 2, serverErrors: 2 } } }),
      ),
    ).toBe("attention");
    expect(
      failureListStatus(
        parseSystemFailures({ failures: { hotFunctions: [{ function: "x", serverErrors: 12 }] } }),
      ),
    ).toBe("critical");
  });

  it("clínica: sem leitura = Sem dados; zero = neutro, sem UNKNOWN", () => {
    expect(clinicalSyncSummary(undefined)).toBe("Sem dados");
    const zero = clinicalSyncSummary(parseSystemFailures({}));
    expect(zero).toBe("0 pendentes");
    expect(zero).not.toContain("UNKNOWN");
    expect(integrationsStatus(parseSystemFailures({ clinicalSync: { unknown: 1 } }))).toBe(
      "attention",
    );
  });
});

describe("C-Level placement", () => {
  it("is an owner-only destination of the Sistema EVA space", () => {
    const system = C_LEVEL_SPACES.find((space) => space.id === "eva_system")!;
    expect(system.items.find((item) => item.href === "/sistema/saude")).toMatchObject({
      ownerOnly: true,
      capability: "executive.read",
    });
  });

  it("probes only the public health endpoints, without credentials", () => {
    const source = fs.readFileSync(
      path.resolve(__dirname, "../../src/lib/eva/system-health.ts"),
      "utf8",
    );
    expect(source).toContain('credentials: "omit"');
    // The portal is probed through a same-origin CRM route, never cross-origin.
    expect(SYSTEM_HEALTH_APPS.filter((app) => app.url).map((app) => app.url)).toEqual([
      "/readyz",
      "/api/system-health/portal-release",
    ]);
  });
});
