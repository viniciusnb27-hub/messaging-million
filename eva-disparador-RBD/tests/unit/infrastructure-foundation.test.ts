import { describe, expect, it } from "vitest";
import { INFRA_DEMO_NODES } from "@/lib/eva/infrastructure/fixtures";
import { normalizeInfraServerObservation } from "@/lib/eva/infrastructure/normalization";
import { evaluateInfraAlerts, recommendInfraCapacity } from "@/lib/eva/infrastructure/rules";
import type { InfraMetricPoint } from "@/lib/eva/infrastructure/contracts";

const now = Date.parse("2026-08-30T12:00:30.000Z");
const at = (secondsAgo: number, value: number): InfraMetricPoint => ({
  ts: new Date(now - secondsAgo * 1_000).toISOString(),
  value,
});

describe("infrastructure local read-only foundation", () => {
  it("normalizes the two explicit demo nodes without remote collection or external effects", () => {
    const nodes = INFRA_DEMO_NODES.map((node) => normalizeInfraServerObservation(node, now));

    expect(nodes.map((node) => node.serverId)).toEqual(["eva-vps", "llm-vps"]);
    expect(nodes.every((node) => node.externalEffects === false)).toBe(true);
    expect(nodes.every((node) => node.state === "HEALTHY")).toBe(true);
    expect(nodes[0]?.memoryUtilizationPct).toBe(50);
    expect(nodes[0]?.rxMbps).toBe(1);
  });

  it("distinguishes stale, unknown and unavailable observations from a healthy zero", () => {
    const source = INFRA_DEMO_NODES[0]!;
    expect(
      normalizeInfraServerObservation({ ...source, observedAt: "2026-08-30T11:58:00.000Z" }, now)
        .state,
    ).toBe("STALE");
    expect(normalizeInfraServerObservation({ ...source, observedAt: null }, now).state).toBe(
      "UNKNOWN",
    );
    expect(normalizeInfraServerObservation({ ...source, reachable: false }, now).state).toBe(
      "UNAVAILABLE",
    );
  });

  it("does not turn a short CPU spike into an alert or capacity upgrade", () => {
    const server = normalizeInfraServerObservation(INFRA_DEMO_NODES[1]!, now);
    const cpuPoints = [at(30, 100), at(0, 100)];

    expect(evaluateInfraAlerts({ server, cpuPoints })).toEqual([]);
    expect(recommendInfraCapacity({ server, cpuPoints, latencyDegraded: true })[0]).toMatchObject({
      state: "NO_ACTION",
      reasonCodes: [],
    });
  });

  it("raises sustained CPU evidence only when latency also supports an upgrade recommendation", () => {
    const server = normalizeInfraServerObservation(INFRA_DEMO_NODES[1]!, now);
    const cpuPoints = [at(360, 90), at(180, 90), at(0, 90)];

    expect(evaluateInfraAlerts({ server, cpuPoints })[0]).toMatchObject({
      reasonCode: "CPU_SUSTAINED_HIGH",
      severity: "WARNING",
    });
    expect(recommendInfraCapacity({ server, cpuPoints, latencyDegraded: false })[0]?.state).toBe(
      "WATCH",
    );
    expect(recommendInfraCapacity({ server, cpuPoints, latencyDegraded: true })[0]?.state).toBe(
      "UPGRADE_RECOMMENDED",
    );
  });

  it("treats stale/unavailable telemetry as facts and prevents a capacity conclusion", () => {
    const stale = normalizeInfraServerObservation(
      { ...INFRA_DEMO_NODES[0]!, observedAt: "2026-08-30T11:58:00.000Z" },
      now,
    );
    const unavailable = normalizeInfraServerObservation(
      { ...INFRA_DEMO_NODES[0]!, reachable: false },
      now,
    );

    expect(evaluateInfraAlerts({ server: stale })[0]?.reasonCode).toBe("TELEMETRY_STALE");
    expect(evaluateInfraAlerts({ server: unavailable })[0]?.reasonCode).toBe("SERVER_UNREACHABLE");
    expect(recommendInfraCapacity({ server: stale })[0]?.state).toBe("INSUFFICIENT_DATA");
  });

  it("requires both available-memory pressure and swap for a memory critical alert", () => {
    const server = normalizeInfraServerObservation(
      {
        ...INFRA_DEMO_NODES[1]!,
        memoryUsedBytes: 16_000_000_000,
        memoryTotalBytes: 17_000_000_000,
        swapUsedBytes: 500_000_000,
      },
      now,
    );
    const memoryPoints = [at(360, 95), at(0, 95)];
    expect(evaluateInfraAlerts({ server, memoryPoints })).toEqual(
      expect.arrayContaining([expect.objectContaining({ reasonCode: "MEMORY_PRESSURE_HIGH" })]),
    );
  });
});
