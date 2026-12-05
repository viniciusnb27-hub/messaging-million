/**
 * Owner alert for critical system health (WhatsApp / e-mail), default OFF.
 *
 * Three independent gates, all off today:
 * 1. the scheduler job (EVA_SYSTEM_HEALTH_ALERT_ENABLED) that calls this Edge;
 * 2. the database flag `eva.system_health_alerts` (created disabled): with it
 *    off, `eva_system_health_alert_cycle` only records state transitions and
 *    returns nothing to send;
 * 3. per channel: the external effect (`whatsapp` / `email`) must be allowed
 *    and the owner's destination configured in the Function secrets.
 *
 * The text carries only the item label, the time and the panel link: no
 * patient, phone, CPF, token or payload.
 */

export type AlertNotification = {
  key: string;
  status: "critical" | "recovered";
  label: string;
  since: string | null;
};

export type AlertCycle = {
  enabled: boolean;
  channels: string[];
  criticalCount: number;
  notify: AlertNotification[];
};

export type AlertChannelResult = {
  channel: "whatsapp" | "email";
  outcome: "sent" | "skipped" | "failed";
  reason: string | null;
};

export type SystemHealthAlertDependencies = {
  runCycle(): Promise<AlertCycle>;
  effectAllowed(effect: "whatsapp" | "email"): Promise<boolean>;
  env(name: string): string | undefined;
  sendWhatsApp(input: { deviceId: string; to: string; text: string }): Promise<void>;
  sendEmail(input: {
    to: string;
    from: string;
    subject: string;
    text: string;
    idempotencyKey: string;
  }): Promise<void>;
  log(event: string, context: Record<string, string | number | boolean | null>): void;
};

const KEY = /^[a-z0-9][a-z0-9_.:-]{0,119}$/;
const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const PHONE = /^\d{12,13}$/;
const EMAIL = /^[^\s@<>]{1,64}@[^\s@<>]{1,190}\.[a-z]{2,}$/i;

/** Reads the RPC answer defensively: anything unexpected means "nothing to send". */
export function parseAlertCycle(input: unknown): AlertCycle {
  const root =
    input && typeof input === "object" && !Array.isArray(input)
      ? (input as Record<string, unknown>)
      : {};
  const list = (value: unknown) => (Array.isArray(value) ? value : []);
  const notify = list(root.notify).flatMap((entry): AlertNotification[] => {
    const item =
      entry && typeof entry === "object" ? (entry as Record<string, unknown>) : ({} as never);
    const key = typeof item.key === "string" ? item.key : "";
    const label = typeof item.label === "string" ? item.label.slice(0, 160) : "";
    if (!KEY.test(key) || !label) return [];
    if (item.status !== "critical" && item.status !== "recovered") return [];
    return [
      {
        key,
        status: item.status,
        label,
        since: typeof item.since === "string" ? item.since : null,
      },
    ];
  });
  return {
    enabled: root.enabled === true,
    channels: list(root.channels).filter((c): c is string => c === "whatsapp" || c === "email"),
    criticalCount: list(root.critical).length,
    notify: root.enabled === true ? notify : [],
  };
}

const TIME = new Intl.DateTimeFormat("pt-BR", {
  timeZone: "America/Sao_Paulo",
  day: "2-digit",
  month: "2-digit",
  hour: "2-digit",
  minute: "2-digit",
});

export type AlertOptions = {
  /** First line of the message. */
  title?: string;
  /** Panel path appended to the public URL. */
  panelPath?: string;
  /** Prefix of the idempotency key, so two alert families never collide. */
  keyPrefix?: string;
};

export function alertText(
  notify: AlertNotification[],
  panelUrl: string | null,
  options: AlertOptions = {},
): string {
  const lines = notify.map((item) => {
    const at = item.since && Number.isFinite(Date.parse(item.since)) ? item.since : null;
    const when = at ? ` (desde ${TIME.format(new Date(at)).replace(", ", " ")})` : "";
    return item.status === "critical"
      ? `CRÍTICO: ${item.label}${when}`
      : `Normalizado: ${item.label}${when}`;
  });
  return [
    options.title ?? "EVA · saúde dos sistemas",
    ...lines,
    ...(panelUrl ? [`Painel: ${panelUrl}${options.panelPath ?? "/sistema/saude"}`] : []),
  ].join("\n");
}

function panelUrl(env: SystemHealthAlertDependencies["env"]): string | null {
  const value = env("EVA_PUBLIC_APP_URL")?.trim().replace(/\/+$/, "");
  return value && /^https:\/\//i.test(value) ? value : null;
}

/** One cycle: record transitions, then (only if everything is on) notify the owner. */
export async function runSystemHealthAlert(
  deps: SystemHealthAlertDependencies,
  options: AlertOptions = {},
) {
  const cycle = await deps.runCycle();
  if (!cycle.enabled || cycle.notify.length === 0) {
    return {
      enabled: cycle.enabled,
      critical: cycle.criticalCount,
      notified: 0,
      channels: [] as AlertChannelResult[],
      externalEffects: false,
    };
  }
  const text = alertText(cycle.notify, panelUrl(deps.env), options);
  const results: AlertChannelResult[] = [];
  const idempotencyKey = `${options.keyPrefix ?? "eva-health"}:${cycle.notify
    .map((n) => `${n.key}:${n.status}:${n.since ?? ""}`)
    .join("|")}`.slice(0, 255);

  for (const channel of ["whatsapp", "email"] as const) {
    if (!cycle.channels.includes(channel)) continue;
    const skip = (reason: string) => {
      results.push({ channel, outcome: "skipped", reason });
      deps.log("system_health_alert_skipped", { channel, reason_code: reason });
    };
    try {
      if (!(await deps.effectAllowed(channel))) {
        skip("external_effect_disabled");
        continue;
      }
      if (channel === "whatsapp") {
        const deviceId = deps.env("EVA_SYSTEM_HEALTH_ALERT_WHATSAPP_DEVICE_ID")?.trim() ?? "";
        const to = deps.env("EVA_SYSTEM_HEALTH_ALERT_WHATSAPP_TO")?.replace(/\D/g, "") ?? "";
        if (!UUID.test(deviceId) || !PHONE.test(to)) {
          skip("whatsapp_destination_unconfigured");
          continue;
        }
        await deps.sendWhatsApp({ deviceId, to, text });
      } else {
        const to = deps.env("EVA_SYSTEM_HEALTH_ALERT_EMAIL_TO")?.trim() ?? "";
        const from = deps.env("EVA_SYSTEM_HEALTH_ALERT_EMAIL_FROM")?.trim() ?? "";
        if (!EMAIL.test(to) || !from) {
          skip("email_destination_unconfigured");
          continue;
        }
        await deps.sendEmail({
          to,
          from,
          subject: cycle.notify.some((n) => n.status === "critical")
            ? "EVA: item crítico na saúde dos sistemas"
            : "EVA: saúde dos sistemas normalizada",
          text,
          idempotencyKey,
        });
      }
      results.push({ channel, outcome: "sent", reason: null });
    } catch (error) {
      const reason =
        error && typeof error === "object" && typeof (error as { code?: unknown }).code === "string"
          ? String((error as { code: string }).code).slice(0, 80)
          : "send_failed";
      results.push({ channel, outcome: "failed", reason });
      deps.log("system_health_alert_failed", { channel, reason_code: reason });
    }
  }
  return {
    enabled: true,
    critical: cycle.criticalCount,
    notified: cycle.notify.length,
    channels: results,
    externalEffects: results.some((r) => r.outcome === "sent"),
  };
}
