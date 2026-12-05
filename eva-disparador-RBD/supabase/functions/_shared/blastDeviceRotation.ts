// Chip rotation rules for campaign dispatch. Pure: no Deno, no network, so the
// blast-processor and the tests share the same decisions.
//
// Before: the first chip denied for "daily capacity exhausted" paused the whole
// campaign, and a campaign paused for "no healthy device" never resumed.
// Now: a denial that only concerns one chip excludes that chip for the rest of
// the run and the next chip is drawn; a campaign paused for lack of chips
// carries a machine-readable pause code so a chip coming back can resume it.

export const PAUSE_CODE_NO_HEALTHY_DEVICE = "no_healthy_device";
export const PAUSE_MESSAGE_NO_HEALTHY_DEVICE = "Nenhum dispositivo saudável está disponível.";
export const ALL_DEVICES_EXHAUSTED_MESSAGE =
  "Todos os chips atingiram o limite diário. O envio continua quando houver folga.";
export const ALL_DEVICES_EXHAUSTED_RETRY_MS = 30 * 60_000;

/** Denials that concern only the chosen chip: draw another one instead of pausing. */
export const DEVICE_SCOPED_DENIALS: ReadonlySet<string> = new Set([
  "device_daily_capacity_exhausted",
  "device_not_dispatchable",
  "device_product_mismatch",
]);

/** Denials that concern the campaign or destination: keep pausing, as before. */
export const CAMPAIGN_SCOPED_DENIALS: ReadonlySet<string> = new Set([
  "reservation_unavailable",
  "previous_delivery_reserved",
  "previous_delivery_unknown",
  "previous_delivery_confirmed",
]);

export function isDeviceScopedDenial(reason: unknown): boolean {
  return typeof reason === "string" && DEVICE_SCOPED_DENIALS.has(reason);
}

/**
 * A reserva achou uma tentativa anterior do mesmo contato ainda aberta ou confirmada: a Edge
 * anterior morreu depois de reservar (talvez depois do sendText). O contato nunca é reenviado.
 */
export function isPreviousDeliveryDenial(reason: unknown): boolean {
  return typeof reason === "string" && reason.startsWith("previous_delivery_");
}

export function isCampaignScopedDenial(reason: unknown): boolean {
  return typeof reason === "string" && CAMPAIGN_SCOPED_DENIALS.has(reason);
}

export type RotatableDevice = {
  id: string;
  status: string;
  health_score: number;
  weight: number;
  daily_limit: number;
  sent_today: number;
  circuit_open_until: string | null;
};

export function eligibleDevices<T extends RotatableDevice>(
  pool: T[],
  excluded: ReadonlySet<string>,
  now: number = Date.now(),
): T[] {
  return pool.filter(
    (device) =>
      !excluded.has(device.id) &&
      device.status === "connected" &&
      device.sent_today < device.daily_limit &&
      (!device.circuit_open_until || new Date(device.circuit_open_until).getTime() <= now),
  );
}

/** Weighted draw: weight × health × headroom. `random` is injectable for tests. */
export function drawDevice<T extends RotatableDevice>(
  pool: T[],
  excluded: ReadonlySet<string> = new Set(),
  random: () => number = Math.random,
  now: number = Date.now(),
): T | null {
  const eligible = eligibleDevices(pool, excluded, now);
  if (eligible.length === 0) return null;
  const weighted = eligible.map((device) => ({
    device,
    weight: Math.max(
      0.0001,
      device.weight *
        device.health_score *
        ((device.daily_limit - device.sent_today) / device.daily_limit),
    ),
  }));
  const total = weighted.reduce((sum, item) => sum + item.weight, 0);
  let cursor = random() * total;
  for (const item of weighted) {
    cursor -= item.weight;
    if (cursor <= 0) return item.device;
  }
  return weighted.at(-1)?.device ?? null;
}

/** Capacity left today across the connected chips of a pool (for the owner's panel). */
export function remainingCapacity(pool: RotatableDevice[], now: number = Date.now()): number {
  return eligibleDevices(pool, new Set(), now).reduce(
    (sum, device) => sum + Math.max(0, device.daily_limit - device.sent_today),
    0,
  );
}

/**
 * Pace between two sends of one campaign. `interval_seconds` is the owner's
 * pace per chip; with N connected chips rotating, the campaign can send N
 * times faster without any chip going faster than the owner chose.
 */
export function paceSecondsPerMessage(intervalSeconds: number, connectedChips: number): number {
  const interval = Number.isFinite(intervalSeconds) ? Math.max(5, intervalSeconds) : 45;
  const chips = Number.isFinite(connectedChips) ? Math.max(1, Math.floor(connectedChips)) : 1;
  return Math.max(5, Math.ceil(interval / chips));
}
