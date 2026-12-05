import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { createRpcCaller } from "@/lib/eva/rpc";

const rpc = createRpcCaller("eva_operacao_rpc_failed");

const rec = (v: unknown): Record<string, unknown> =>
  v && typeof v === "object" && !Array.isArray(v) ? (v as Record<string, unknown>) : {};
const list = (v: unknown): unknown[] => (Array.isArray(v) ? v : []);
const str = (v: unknown): string | null => (typeof v === "string" ? v : null);
const num = (v: unknown): number | null => (typeof v === "number" && Number.isFinite(v) ? v : null);

// ── Alertas no WhatsApp do C-level ───────────────────────────────────────────────────────────
export type AlertRecipient = { id: string; label: string; phone: string; active: boolean };
export type AlertConfig = {
  enabled: boolean;
  empresaId: string | null;
  autoRecipients: { label: string; phone: string }[];
  deviceId: string | null;
  windowStart: string;
  windowEnd: string;
  cooldownMinutes: number;
  recipients: AlertRecipient[];
  devices: { id: string; name: string; status: string }[];
};

export function parseAlertConfig(input: unknown): AlertConfig {
  const root = rec(input);
  return {
    enabled: root.enabled === true,
    empresaId: str(root.empresaId),
    autoRecipients: list(root.autoRecipients).flatMap((r) => {
      const x = rec(r);
      const phone = str(x.phone);
      return phone ? [{ label: str(x.label) ?? "C-level", phone }] : [];
    }),
    deviceId: str(root.deviceId),
    windowStart: str(root.windowStart) ?? "07:00",
    windowEnd: str(root.windowEnd) ?? "22:00",
    cooldownMinutes: num(root.cooldownMinutes) ?? 60,
    recipients: list(root.recipients).flatMap((r) => {
      const x = rec(r);
      const id = str(x.id);
      return id
        ? [{ id, label: str(x.label) ?? "", phone: str(x.phone) ?? "", active: x.active !== false }]
        : [];
    }),
    devices: list(root.devices).flatMap((d) => {
      const x = rec(d);
      const id = str(x.id);
      return id ? [{ id, name: str(x.name) ?? "Chip", status: str(x.status) ?? "" }] : [];
    }),
  };
}

export function maskPhone(phone: string): string {
  const d = phone.replace(/\D/g, "");
  return d.length < 8 ? "—" : `+${d.slice(0, 2)} ${d.slice(2, 4)} •••••${d.slice(-4)}`;
}

export function useAlertConfig(enabled: boolean) {
  return useQuery({
    queryKey: ["eva-clevel-alert-config"],
    enabled,
    retry: false,
    staleTime: 15_000,
    queryFn: async () => parseAlertConfig(await rpc("eva_clevel_alert_config")),
  });
}

export function useAlertConfigMutations() {
  const qc = useQueryClient();
  const done = () => void qc.invalidateQueries({ queryKey: ["eva-clevel-alert-config"] });
  const saveRecipient = useMutation({
    mutationFn: (v: { id: string | null; label: string; phone: string; active: boolean }) =>
      rpc("eva_clevel_alert_recipient_save", {
        p_id: v.id,
        p_label: v.label,
        p_phone: v.phone,
        p_active: v.active,
      }),
    onSuccess: done,
  });
  const saveSettings = useMutation({
    mutationFn: (v: {
      deviceId: string | null;
      empresaId: string;
      windowStart: string;
      windowEnd: string;
      cooldownMinutes: number;
    }) =>
      rpc("eva_clevel_alert_settings_save", {
        p_device_id: v.deviceId,
        p_empresa: v.empresaId,
        p_window_start: v.windowStart,
        p_window_end: v.windowEnd,
        p_cooldown_minutes: v.cooldownMinutes,
      }),
    onSuccess: done,
  });
  const removeRecipient = useMutation({
    mutationFn: (id: string) => rpc("eva_clevel_alert_recipient_remove", { p_id: id }),
    onSuccess: done,
  });
  return { saveRecipient, saveSettings, removeRecipient };
}

// ── Robôs do agendador ───────────────────────────────────────────────────────────────────────
export type RobotRow = {
  job: string;
  enabled: boolean;
  intervalMs: number | null;
  lastRunAt: string | null;
  lastStatus: "success" | "failure" | null;
  failureKind: string | null;
  failureStatus: number | null;
  consecutiveFailures: number;
  reportedAt: string | null;
};
export type RobotState = "off" | "ok" | "error" | "waiting" | "silent";

export function parseRobots(input: unknown): RobotRow[] {
  return list(rec(input).robots).flatMap((r) => {
    const x = rec(r);
    const job = str(x.job);
    if (!job) return [];
    return [
      {
        job,
        enabled: x.enabled === true,
        intervalMs: num(x.intervalMs),
        lastRunAt: str(x.lastRunAt),
        lastStatus: x.lastStatus === "success" || x.lastStatus === "failure" ? x.lastStatus : null,
        failureKind: str(x.failureKind),
        failureStatus: num(x.failureStatus),
        consecutiveFailures: num(x.consecutiveFailures) ?? 0,
        reportedAt: str(x.reportedAt),
      },
    ];
  });
}

/** "silent" = o agendador parou de reportar (>5 min): o estado abaixo é antigo. */
export function robotState(row: RobotRow, now = Date.now()): RobotState {
  const reported = row.reportedAt ? Date.parse(row.reportedAt) : NaN;
  if (!Number.isFinite(reported) || now - reported > 5 * 60_000) return "silent";
  if (!row.enabled) return "off";
  if (row.lastStatus === "failure") return "error";
  return row.lastStatus === "success" ? "ok" : "waiting";
}

export function useSchedulerRobots(enabled: boolean) {
  return useQuery({
    queryKey: ["eva-scheduler-robots"],
    enabled,
    retry: false,
    staleTime: 15_000,
    refetchInterval: enabled ? 60_000 : false,
    queryFn: async () => parseRobots(await rpc("eva_c_level_scheduler_robots")),
  });
}

// ── Limites de gasto por integração ──────────────────────────────────────────────────────────
export type SpendStatus = {
  enabled: boolean;
  dailyLimitCents: number | null;
  monthlyLimitCents: number | null;
  pauseOnExceed: boolean;
  unitCostCentsPer1kChars: number | null;
  spentDayCents: number;
  spentMonthCents: number;
  pausedAt: string | null;
  pausedReason: string | null;
};

export function parseSpendStatus(input: unknown): SpendStatus {
  const x = rec(input);
  return {
    enabled: x.enabled === true,
    dailyLimitCents: num(x.dailyLimitCents),
    monthlyLimitCents: num(x.monthlyLimitCents),
    pauseOnExceed: x.pauseOnExceed === true,
    unitCostCentsPer1kChars: num(x.unitCostCentsPer1kChars),
    spentDayCents: num(x.spentDayCents) ?? 0,
    spentMonthCents: num(x.spentMonthCents) ?? 0,
    pausedAt: str(x.pausedAt),
    pausedReason: str(x.pausedReason),
  };
}

export function spendPercent(spent: number, limit: number | null): number | null {
  return limit && limit > 0 ? Math.floor((spent * 100) / limit) : null;
}
export const centsToReais = (cents: number | null) =>
  cents === null ? "" : (cents / 100).toFixed(2).replace(".", ",");
/** "" = sem limite (null); número inválido ou <= 0 = NaN. */
export function reaisToCents(text: string): number | null {
  const clean = text.trim().replace(/\./g, "").replace(",", ".");
  if (!clean) return null;
  const n = Number(clean);
  return Number.isFinite(n) && n > 0 ? Math.round(n * 100) : Number.NaN;
}

export function useSpendStatus(empresaId: string | null, key: string) {
  return useQuery({
    queryKey: ["eva-spend-limit", empresaId, key],
    enabled: Boolean(empresaId),
    retry: false,
    staleTime: 30_000,
    queryFn: async () =>
      parseSpendStatus(
        await rpc("eva_integration_spend_status", { p_empresa: empresaId, p_key: key }),
      ),
  });
}

export function useSpendMutations(empresaId: string | null, key: string) {
  const qc = useQueryClient();
  const done = () => void qc.invalidateQueries({ queryKey: ["eva-spend-limit", empresaId, key] });
  const save = useMutation({
    mutationFn: (v: {
      dailyCents: number | null;
      monthlyCents: number | null;
      pauseOnExceed: boolean;
      unitCost: number | null;
    }) =>
      rpc("eva_integration_spend_limit_save", {
        p_empresa: empresaId,
        p_key: key,
        p_daily_cents: v.dailyCents,
        p_monthly_cents: v.monthlyCents,
        p_pause_on_exceed: v.pauseOnExceed,
        p_unit_cost: v.unitCost,
      }),
    onSuccess: done,
  });
  const resume = useMutation({
    mutationFn: () => rpc("eva_integration_spend_resume", { p_empresa: empresaId, p_key: key }),
    onSuccess: done,
  });
  return { save, resume };
}

// ── Pausar todos os Flows ────────────────────────────────────────────────────────────────────
export type FlowPauseStatus = {
  paused: boolean;
  pausedAt: string | null;
  pausedBy: string | null;
  flows: number;
  publishedFlows: number;
};

export function parseFlowPause(input: unknown): FlowPauseStatus {
  const x = rec(input);
  return {
    paused: x.paused === true,
    pausedAt: str(x.pausedAt),
    pausedBy: str(x.pausedBy),
    flows: num(x.flows) ?? 0,
    publishedFlows: num(x.publishedFlows) ?? 0,
  };
}

export function useFlowPause(empresaId: string | null) {
  const qc = useQueryClient();
  const status = useQuery({
    queryKey: ["eva-flow-pause", empresaId],
    enabled: Boolean(empresaId),
    retry: false,
    staleTime: 15_000,
    queryFn: async () =>
      parseFlowPause(await rpc("eva_flow_pause_status", { p_empresa: empresaId })),
  });
  const done = () => {
    void qc.invalidateQueries({ queryKey: ["eva-flow-pause", empresaId] });
    void qc.invalidateQueries({ queryKey: ["eva-fluxos"] });
  };
  const pause = useMutation({
    mutationFn: (reason: string | null) =>
      rpc("eva_flow_pause_all", { p_empresa: empresaId, p_reason: reason }),
    onSuccess: done,
  });
  const resume = useMutation({
    mutationFn: () => rpc("eva_flow_resume_all", { p_empresa: empresaId }),
    onSuccess: done,
  });
  return { status, pause, resume };
}

// ── Fila de disparos ATIVA / PAUSADA ─────────────────────────────────────────────────────────
export type DispatchQueueStatus = {
  active: boolean;
  effective: boolean;
  effectMode: string | null;
  changedAt: string | null;
  changedBy: string | null;
  reason: string | null;
};

export function parseDispatchQueue(input: unknown): DispatchQueueStatus {
  const x = rec(input);
  return {
    active: x.active === true,
    effective: x.effective === true,
    effectMode: str(x.effectMode),
    changedAt: str(x.changedAt),
    changedBy: str(x.changedBy),
    reason: str(x.reason),
  };
}

export function useDispatchQueue(enabled: boolean, empresaId: string | null) {
  const qc = useQueryClient();
  const status = useQuery({
    queryKey: ["eva-dispatch-queue"],
    enabled,
    retry: false,
    staleTime: 15_000,
    queryFn: async () => parseDispatchQueue(await rpc("eva_clevel_dispatch_queue_status")),
  });
  const set = useMutation({
    mutationFn: (v: { active: boolean; reason: string | null }) =>
      rpc("eva_clevel_dispatch_queue_set", {
        p_active: v.active,
        p_empresa: empresaId,
        p_reason: v.reason,
      }),
    onSuccess: () => void qc.invalidateQueries({ queryKey: ["eva-dispatch-queue"] }),
  });
  return { status, set };
}
