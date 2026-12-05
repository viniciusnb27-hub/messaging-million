/**
 * Central de saúde dos sistemas (C-Level → Sistema EVA).
 *
 * Two sources, both read-only:
 * - app probes: `/readyz` of the CRM (same origin) and `/releasez` of the
 *   patient portal, which expose the active release in `X-EVA-Release`;
 * - `eva_c_level_system_health()`: queue, scheduler-lease and chip counts,
 *   restricted to the active C-Level owner;
 * - `eva_c_level_system_failures()`: the last 24 h of Edge failures by reason
 *   code, stalled queues, Asaas webhook 4xx/5xx, disconnected chips, LSX
 *   UNKNOWN syncs and the items the owner alert considers critical.
 */

export type HealthStatus = "ok" | "attention" | "critical" | "unknown";

export type SystemHealthApp = {
  key: string;
  label: string;
  product: "eva" | "gestorflow" | "mobipedidos";
  /** Null while the product has no published domain yet. */
  url: string | null;
  note?: string;
};

export const SYSTEM_HEALTH_APPS: readonly SystemHealthApp[] = [
  { key: "crm", label: "CRM da EVA", product: "eva", url: "/readyz" },
  {
    key: "portal",
    label: "Portal do paciente",
    product: "eva",
    // Same-origin CRM route that reads the portal's /releasez on the server
    // (no browser CORS, no change in the patient host).
    url: "/api/system-health/portal-release",
  },
  {
    key: "gestorflow",
    label: "GestorFlow (por cliente)",
    product: "gestorflow",
    url: null,
    note: "Entra aqui quando cada cliente tiver domínio publicado.",
  },
  {
    key: "mobipedidos",
    label: "MobiPedidos",
    product: "mobipedidos",
    url: null,
    note: "Entra aqui quando o MobiPedidos publicar o endpoint de saúde.",
  },
];

export type AppProbe = {
  key: string;
  status: HealthStatus;
  httpStatus: number | null;
  release: string | null;
  latencyMs: number | null;
  error: string | null;
};

const RELEASE_RE = /^[0-9a-f]{40}$/;

export async function probeApp(
  app: SystemHealthApp,
  fetcher: typeof fetch = fetch,
  timeoutMs = 4_000,
  now: () => number = () => Date.now(),
): Promise<AppProbe> {
  if (!app.url) {
    return {
      key: app.key,
      status: "unknown",
      httpStatus: null,
      release: null,
      latencyMs: null,
      error: null,
    };
  }
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), timeoutMs);
  const started = now();
  try {
    const response = await fetcher(app.url, {
      method: "GET",
      cache: "no-store",
      credentials: "omit",
      signal: controller.signal,
    });
    const header = response.headers.get("x-eva-release")?.trim().toLowerCase() ?? "";
    return {
      key: app.key,
      status: response.ok ? "ok" : "critical",
      httpStatus: response.status,
      release: RELEASE_RE.test(header) ? header : null,
      latencyMs: now() - started,
      error: response.ok ? null : `HTTP ${response.status}`,
    };
  } catch (error) {
    return {
      key: app.key,
      status: "critical",
      httpStatus: null,
      release: null,
      latencyMs: null,
      error: controller.signal.aborted
        ? "sem resposta em 4 s"
        : error instanceof Error
          ? error.message
          : "falha de rede",
    };
  } finally {
    clearTimeout(timer);
  }
}

export type QueueHealth = {
  key: string;
  label: string;
  worker: string;
  pending: number;
  stale: number;
  escalated: number;
  oldestAgeSeconds: number | null;
  thresholdSeconds: number;
  status: HealthStatus;
};

export type ChipHealth = {
  id: string;
  name: string;
  status: string;
  sentToday: number;
  dailyLimit: number;
  failureStreak: number;
  circuitOpen: boolean;
  lastHealthCheckAt: string | null;
  /** Dispositivo que não está atribuído a nenhuma empresa. */
  unassigned: boolean;
};

export type SchedulerLease = {
  job: string;
  lockedUntil: string | null;
  updatedAt: string | null;
  ageSeconds: number | null;
};

export type SystemHealthSnapshot = {
  generatedAt: string | null;
  queues: QueueHealth[];
  scheduler: { leases: SchedulerLease[] };
  chips: {
    total: number;
    connected: number;
    /** Fora do ar: não conectado ou com o circuito aberto (a mesma conta do Cockpit). */
    failing: number;
    /** Dispositivos sem empresa: entram no total daqui, mas não nos números do Cockpit. */
    unassigned: number;
    sentToday: number;
    capacityToday: number;
    nearCap: number;
    devices: ChipHealth[];
  };
  alerts: { flag: string; enabled: boolean };
};

const asRecord = (value: unknown): Record<string, unknown> =>
  value && typeof value === "object" && !Array.isArray(value)
    ? (value as Record<string, unknown>)
    : {};
const asList = (value: unknown): unknown[] => (Array.isArray(value) ? value : []);
const asNumber = (value: unknown, fallback = 0) =>
  typeof value === "number" && Number.isFinite(value)
    ? value
    : typeof value === "string" && value.trim() !== "" && Number.isFinite(Number(value))
      ? Number(value)
      : fallback;
const asNullableNumber = (value: unknown) =>
  value === null || value === undefined ? null : asNumber(value);
const asText = (value: unknown, fallback = "") => (typeof value === "string" ? value : fallback);
const asStatus = (value: unknown): HealthStatus =>
  value === "ok" || value === "attention" || value === "critical" ? value : "unknown";

export function parseSystemHealth(input: unknown): SystemHealthSnapshot {
  const root = asRecord(input);
  const chips = asRecord(root.chips);
  const alerts = asRecord(root.alerts);
  return {
    generatedAt: asText(root.generatedAt) || null,
    queues: asList(root.queues).map((entry) => {
      const q = asRecord(entry);
      return {
        key: asText(q.key),
        label: asText(q.label, asText(q.key)),
        worker: asText(q.worker),
        pending: asNumber(q.pending),
        stale: asNumber(q.stale),
        escalated: asNumber(q.escalated),
        oldestAgeSeconds: asNullableNumber(q.oldestAgeSeconds),
        thresholdSeconds: asNumber(q.thresholdSeconds),
        status: asStatus(q.status),
      };
    }),
    scheduler: {
      leases: asList(asRecord(root.scheduler).leases).map((entry) => {
        const l = asRecord(entry);
        return {
          job: asText(l.job),
          lockedUntil: asText(l.lockedUntil) || null,
          updatedAt: asText(l.updatedAt) || null,
          ageSeconds: asNullableNumber(l.ageSeconds),
        };
      }),
    },
    chips: {
      total: asNumber(chips.total),
      connected: asNumber(chips.connected),
      failing: asNumber(chips.failing),
      unassigned: asNumber(chips.unassigned),
      sentToday: asNumber(chips.sentToday),
      capacityToday: asNumber(chips.capacityToday),
      nearCap: asNumber(chips.nearCap),
      devices: asList(chips.devices).map((entry) => {
        const d = asRecord(entry);
        return {
          id: asText(d.id),
          name: asText(d.name, "Chip"),
          status: asText(d.status, "unknown"),
          sentToday: asNumber(d.sentToday),
          dailyLimit: asNumber(d.dailyLimit, 200),
          failureStreak: asNumber(d.failureStreak),
          circuitOpen: d.circuitOpen === true,
          lastHealthCheckAt: asText(d.lastHealthCheckAt) || null,
          unassigned: d.unassigned === true,
        };
      }),
    },
    alerts: {
      flag: asText(alerts.flag, "eva.system_health_alerts"),
      enabled: alerts.enabled === true,
    },
  };
}

export type FailureEntry = {
  fn: string;
  event: string;
  reasonCode: string;
  httpStatus: number | null;
  occurrences: number;
  lastSeenAt: string | null;
};

export type CriticalItem = { key: string; label: string };

export type SystemFailuresSnapshot = {
  generatedAt: string | null;
  totals: { total: number; serverErrors: number; distinctReasons: number };
  top: FailureEntry[];
  hotFunctions: { fn: string; serverErrors: number }[];
  asaasWebhook: {
    clientErrors24h: number;
    serverErrors24h: number;
    serverErrorsLastHour: number;
    byReason: { reasonCode: string; httpStatus: number | null; occurrences: number }[];
  };
  queues: {
    key: string;
    label: string;
    oldestPendingSeconds: number | null;
    criticalAfterSeconds: number;
    stalled: boolean;
  }[];
  chips: {
    inScope: number;
    connected: number;
    disconnected: number;
    devices: { id: string; name: string; status: string }[];
  };
  clinicalSync: {
    unknown: number;
    unknownChanged24h: number;
    escalated: number;
    oldestUnknownSeconds: number | null;
  };
  critical: CriticalItem[];
  alerts: {
    flag: string;
    enabled: boolean;
    open: { key: string; label: string; since: string | null; lastNotifiedAt: string | null }[];
  };
};

export function parseSystemFailures(input: unknown): SystemFailuresSnapshot {
  const root = asRecord(input);
  const failures = asRecord(root.failures);
  const totals = asRecord(failures.totals);
  const webhook = asRecord(root.asaasWebhook);
  const chips = asRecord(root.chips);
  const clinical = asRecord(root.clinicalSync);
  const alerts = asRecord(root.alerts);
  return {
    generatedAt: asText(root.generatedAt) || null,
    totals: {
      total: asNumber(totals.total),
      serverErrors: asNumber(totals.serverErrors),
      distinctReasons: asNumber(totals.distinctReasons),
    },
    top: asList(failures.top).map((entry) => {
      const f = asRecord(entry);
      return {
        fn: asText(f.function),
        event: asText(f.event),
        reasonCode: asText(f.reasonCode),
        httpStatus: asNullableNumber(f.httpStatus),
        occurrences: asNumber(f.occurrences),
        lastSeenAt: asText(f.lastSeenAt) || null,
      };
    }),
    hotFunctions: asList(failures.hotFunctions).map((entry) => {
      const h = asRecord(entry);
      return { fn: asText(h.function), serverErrors: asNumber(h.serverErrors) };
    }),
    asaasWebhook: {
      clientErrors24h: asNumber(webhook.clientErrors24h),
      serverErrors24h: asNumber(webhook.serverErrors24h),
      serverErrorsLastHour: asNumber(webhook.serverErrorsLastHour),
      byReason: asList(webhook.byReason).map((entry) => {
        const r = asRecord(entry);
        return {
          reasonCode: asText(r.reasonCode),
          httpStatus: asNullableNumber(r.httpStatus),
          occurrences: asNumber(r.occurrences),
        };
      }),
    },
    queues: asList(root.queues).map((entry) => {
      const q = asRecord(entry);
      return {
        key: asText(q.key),
        label: asText(q.label, asText(q.key)),
        oldestPendingSeconds: asNullableNumber(q.oldestPendingSeconds),
        criticalAfterSeconds: asNumber(q.criticalAfterSeconds),
        stalled: q.stalled === true,
      };
    }),
    chips: {
      inScope: asNumber(chips.inScope),
      connected: asNumber(chips.connected),
      disconnected: asNumber(chips.disconnected),
      devices: asList(chips.devices).map((entry) => {
        const d = asRecord(entry);
        return { id: asText(d.id), name: asText(d.name, "Chip"), status: asText(d.status) };
      }),
    },
    clinicalSync: {
      unknown: asNumber(clinical.unknown),
      unknownChanged24h: asNumber(clinical.unknownChanged24h),
      escalated: asNumber(clinical.escalated),
      oldestUnknownSeconds: asNullableNumber(clinical.oldestUnknownSeconds),
    },
    critical: asList(root.critical).map((entry) => {
      const c = asRecord(entry);
      return { key: asText(c.key), label: asText(c.label, asText(c.key)) };
    }),
    alerts: {
      flag: asText(alerts.flag, "eva.system_health_alerts"),
      enabled: alerts.enabled === true,
      open: asList(alerts.open).map((entry) => {
        const o = asRecord(entry);
        return {
          key: asText(o.key),
          label: asText(o.label, asText(o.key)),
          since: asText(o.since) || null,
          lastNotifiedAt: asText(o.lastNotifiedAt) || null,
        };
      }),
    },
  };
}

/** Critical items win; any failure, 4xx/5xx or disconnected chip is attention. */
export function failuresStatus(snapshot: SystemFailuresSnapshot): HealthStatus {
  if (snapshot.critical.length > 0) return "critical";
  if (
    snapshot.totals.serverErrors > 0 ||
    snapshot.asaasWebhook.serverErrors24h > 0 ||
    snapshot.chips.disconnected > 0 ||
    snapshot.clinicalSync.unknown > 0
  )
    return "attention";
  return "ok";
}

/**
 * Selo do cartão "Falhas nas últimas 24 h": olha só as falhas de edge. Itens críticos de fila,
 * chip ou clínica têm cartão próprio e não podem acender este selo com 0 falhas.
 */
export function failureListStatus(snapshot: SystemFailuresSnapshot): HealthStatus {
  if (snapshot.hotFunctions.length > 0) return "critical";
  if (snapshot.totals.serverErrors > 0) return "attention";
  return "ok";
}

/** Selo do cartão "Webhook do Asaas, chips e clínica": só esses três sinais. */
export function integrationsStatus(snapshot: SystemFailuresSnapshot): HealthStatus {
  const own = snapshot.critical.some(
    (item) =>
      item.key.startsWith("asaas_webhook:") ||
      item.key.startsWith("chips:") ||
      item.key.startsWith("lsx:"),
  );
  if (own) return "critical";
  if (
    snapshot.asaasWebhook.serverErrors24h > 0 ||
    snapshot.chips.disconnected > 0 ||
    snapshot.clinicalSync.unknown > 0
  )
    return "attention";
  return "ok";
}

/** Sem leitura do painel vira "Sem dados"; nunca o código cru UNKNOWN. */
export function clinicalSyncSummary(snapshot: SystemFailuresSnapshot | undefined): string {
  if (!snapshot) return "Sem dados";
  const c = snapshot.clinicalSync;
  if (c.unknown === 0) return "0 pendentes";
  return `${c.unknown} pendentes · ${c.unknownChanged24h} nas últimas 24 h · ${c.escalated} após 6 tentativas · mais antiga ${formatAge(c.oldestUnknownSeconds)}`;
}

const CHIP_STATUS_LABEL: Record<string, string> = {
  connected: "Conectado",
  disconnected: "Desconectado",
  error: "Com erro",
  connecting: "Conectando",
  qrcode: "Aguardando leitura do QR",
};

/** O dono lê o estado do chip em português, nunca o código do provedor. */
export function chipStatusLabel(status: string): string {
  return CHIP_STATUS_LABEL[status] ?? "Sem leitura";
}

/**
 * O agendador roda na VPS e só deixa no banco a reserva das rotinas que pedem vez. Sem reserva
 * recente a tela diz "sem leitura" em vez de "Normal": quem prova que ele anda são as filas.
 */
export const SCHEDULER_LEASE_FRESH_SECONDS = 900;

export function schedulerStatus(leases: readonly SchedulerLease[]): HealthStatus {
  return leases.some(
    (lease) => lease.ageSeconds !== null && lease.ageSeconds <= SCHEDULER_LEASE_FRESH_SECONDS,
  )
    ? "ok"
    : "unknown";
}

export function chipStatus(chip: ChipHealth): HealthStatus {
  if (chip.circuitOpen || chip.status === "error") return "critical";
  if (chip.status !== "connected" || chip.failureStreak > 0) return "attention";
  if (chip.sentToday >= chip.dailyLimit * 0.9) return "attention";
  return "ok";
}

/** The worst status wins; `unknown` only when nothing is known. */
export function worstStatus(statuses: readonly HealthStatus[]): HealthStatus {
  if (statuses.includes("critical")) return "critical";
  if (statuses.includes("attention")) return "attention";
  if (statuses.includes("ok")) return "ok";
  return "unknown";
}

/** Apps on the same product must run the same release; a mismatch needs attention. */
export function releaseMismatch(probes: readonly AppProbe[]): boolean {
  const releases = new Set(probes.map((p) => p.release).filter(Boolean));
  return releases.size > 1;
}

export function formatAge(seconds: number | null): string {
  if (seconds === null || !Number.isFinite(seconds)) return "—";
  if (seconds < 60) return `${Math.max(0, Math.round(seconds))} s`;
  if (seconds < 3600) return `${Math.round(seconds / 60)} min`;
  if (seconds < 86_400) return `${Math.round(seconds / 3600)} h`;
  return `${Math.round(seconds / 86_400)} d`;
}
