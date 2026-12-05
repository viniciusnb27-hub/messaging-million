import type {
  InfraAlert,
  InfraCapacityRecommendation,
  InfraMetricPoint,
  InfraReasonCode,
  InfraServerSummary,
} from "./contracts";

const MINUTE = 60;

function sustainedAbove(
  points: readonly InfraMetricPoint[],
  threshold: number,
  seconds: number,
): boolean {
  const valid = points.filter((point) => point.value != null && Number.isFinite(point.value));
  if (valid.length < 2) return false;
  const newest = new Date(valid.at(-1)!.ts).getTime();
  const earliestAccepted = newest - seconds * 1_000;
  return (
    valid.some((point) => new Date(point.ts).getTime() <= earliestAccepted) &&
    valid
      .filter((point) => new Date(point.ts).getTime() >= earliestAccepted)
      .every((point) => point.value! >= threshold)
  );
}

function alert(
  server: InfraServerSummary,
  metricKey: string,
  severity: InfraAlert["severity"],
  reasonCode: InfraReasonCode,
  currentValue: number | null,
  thresholdValue: number | null,
  windowSeconds: number | null,
  message: string,
): InfraAlert {
  return {
    id: `${server.serverId}:${reasonCode}`,
    serverId: server.serverId,
    metricKey,
    severity,
    state: "ACTIVE",
    reasonCode,
    currentValue,
    thresholdValue,
    windowSeconds,
    message,
  };
}

export function evaluateInfraAlerts(input: {
  server: InfraServerSummary;
  cpuPoints?: readonly InfraMetricPoint[];
  memoryPoints?: readonly InfraMetricPoint[];
}): InfraAlert[] {
  const { server } = input;
  if (server.state === "UNAVAILABLE")
    return [
      alert(
        server,
        "reachability",
        "CRITICAL",
        "SERVER_UNREACHABLE",
        null,
        null,
        null,
        "Servidor indisponível.",
      ),
    ];
  if (server.state === "STALE")
    return [
      alert(
        server,
        "freshness",
        "WARNING",
        "TELEMETRY_STALE",
        server.freshnessSeconds,
        60,
        60,
        "Telemetria desatualizada.",
      ),
    ];
  if (server.state === "UNKNOWN") return [];

  const alerts: InfraAlert[] = [];
  if (sustainedAbove(input.cpuPoints ?? [], 95, 3 * MINUTE))
    alerts.push(
      alert(
        server,
        "cpu",
        "CRITICAL",
        "CPU_SUSTAINED_HIGH",
        server.cpuUtilizationPct,
        95,
        3 * MINUTE,
        "CPU crítica de forma sustentada.",
      ),
    );
  else if (sustainedAbove(input.cpuPoints ?? [], 85, 5 * MINUTE))
    alerts.push(
      alert(
        server,
        "cpu",
        "WARNING",
        "CPU_SUSTAINED_HIGH",
        server.cpuUtilizationPct,
        85,
        5 * MINUTE,
        "CPU elevada de forma sustentada.",
      ),
    );

  if (
    sustainedAbove(input.memoryPoints ?? [], 90, 5 * MINUTE) &&
    (server.swapUtilizationPct ?? 0) > 0
  )
    alerts.push(
      alert(
        server,
        "memory",
        "CRITICAL",
        "MEMORY_PRESSURE_HIGH",
        server.memoryUtilizationPct,
        90,
        5 * MINUTE,
        "Pressão de memória com swap.",
      ),
    );
  if ((server.storageUtilizationPct ?? 0) >= 90)
    alerts.push(
      alert(
        server,
        "storage",
        "CRITICAL",
        "STORAGE_USAGE_HIGH",
        server.storageUtilizationPct,
        90,
        null,
        "Armazenamento crítico.",
      ),
    );
  else if ((server.storageUtilizationPct ?? 0) >= 80)
    alerts.push(
      alert(
        server,
        "storage",
        "WARNING",
        "STORAGE_USAGE_HIGH",
        server.storageUtilizationPct,
        80,
        null,
        "Armazenamento elevado.",
      ),
    );
  if ((server.networkErrorRate ?? 0) > 0)
    alerts.push(
      alert(
        server,
        "network_errors",
        "WARNING",
        "NETWORK_ERRORS_HIGH",
        server.networkErrorRate,
        0,
        null,
        "Erros de rede observados.",
      ),
    );
  if ((server.networkDroppedRate ?? 0) > 0)
    alerts.push(
      alert(
        server,
        "network_drops",
        "WARNING",
        "NETWORK_DROPS_HIGH",
        server.networkDroppedRate,
        0,
        null,
        "Pacotes descartados observados.",
      ),
    );
  return alerts;
}

export function recommendInfraCapacity(input: {
  server: InfraServerSummary;
  cpuPoints?: readonly InfraMetricPoint[];
  latencyDegraded?: boolean;
}): InfraCapacityRecommendation[] {
  const { server } = input;
  if (server.state === "UNKNOWN" || server.state === "STALE" || server.state === "UNAVAILABLE")
    return [
      {
        serverId: server.serverId,
        resource: "OTHER",
        state: "INSUFFICIENT_DATA",
        confidence: null,
        reasonCodes: [server.state === "STALE" ? "TELEMETRY_STALE" : "INSUFFICIENT_HISTORY"],
        evidenceWindow: "indisponível",
        projectedThresholdAt: null,
        humanSummary: "Dados insuficientes para recomendar capacidade.",
      },
    ];
  const cpuSustained = sustainedAbove(input.cpuPoints ?? [], 85, 5 * MINUTE);
  const cpuUpgrade = cpuSustained && input.latencyDegraded === true;
  return [
    {
      serverId: server.serverId,
      resource: "CPU",
      state: cpuUpgrade ? "UPGRADE_RECOMMENDED" : cpuSustained ? "WATCH" : "NO_ACTION",
      confidence: cpuSustained ? (cpuUpgrade ? 0.9 : 0.65) : 0.8,
      reasonCodes: cpuSustained ? ["CPU_SUSTAINED_HIGH"] : [],
      evidenceWindow: "5m",
      projectedThresholdAt: null,
      humanSummary: cpuUpgrade
        ? "CPU elevada de forma sustentada correlacionada com degradação de latência."
        : cpuSustained
          ? "CPU elevada de forma sustentada; acompanhar antes de escalar."
          : "Sem evidência suficiente de pressão sustentada de CPU.",
    },
  ];
}
