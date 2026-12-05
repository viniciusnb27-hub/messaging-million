// Readiness rules for devices backed by a Salvy virtual number. The Edge
// wrapper in salvy.ts turns a denial into an HttpError; this module has no
// imports so it is unit-testable outside Deno.

export type SalvyDispatchDenial =
  | "salvy_dispatch_guard_unavailable"
  | "salvy_activation_guard_unavailable"
  | "salvy_number_not_active"
  | "salvy_activation_incomplete";

export type SalvyDispatchReadiness =
  | { ready: true; salvyLinked: boolean }
  | { ready: false; status: 409 | 503; code: SalvyDispatchDenial };

type DbError = { code?: string | null } | null;
type QueryResult<T> = { data: T | null; error: DbError };

// Structural subset of the Supabase client, so the guard and its test double
// share one shape without depending on the generated schema types.
export type SalvyReadinessClient = {
  from: (table: string) => any;
  rpc: (fn: string, args: Record<string, unknown>) => any;
};

const OPEN_ACTIVATION = [
  "pending",
  "pairing_required",
  "sms_requested",
  "sms_received",
  "requires_operator",
];
const DENIALS: SalvyDispatchDenial[] = [
  "salvy_dispatch_guard_unavailable",
  "salvy_activation_guard_unavailable",
  "salvy_number_not_active",
  "salvy_activation_incomplete",
];

// PostgREST: PGRST202 = unknown RPC, PGRST205 = unknown table. Postgres:
// 42883 = undefined function, 42P01 = undefined table.
function isMissingFunction(error: DbError): boolean {
  return error?.code === "PGRST202" || error?.code === "42883";
}
function isMissingRelation(error: DbError): boolean {
  return error?.code === "PGRST205" || error?.code === "42P01";
}

function deny(status: 409 | 503, code: SalvyDispatchDenial): SalvyDispatchReadiness {
  return { ready: false, status, code };
}

/**
 * Brazilian WhatsApp JIDs often omit the mobile ninth digit. Both sides are
 * reduced to digits and the ninth digit is restored before comparing, the same
 * way canonicalPhone() does. Mirrors private.eva_salvy_phones_match in SQL.
 */
export function salvyPhonesMatch(left: unknown, right: unknown): boolean {
  const canonical = (value: unknown) => {
    let digits = String(value ?? "")
      .replace(/@.*$/, "")
      .replace(/\D/g, "");
    if (digits.startsWith("55") && digits.length === 12) {
      digits = `${digits.slice(0, 4)}9${digits.slice(4)}`;
    }
    return digits;
  };
  const a = canonical(left);
  return a.length >= 10 && a === canonical(right);
}

/** Interprets the jsonb returned by public.eva_salvy_device_dispatch_readiness. */
export function readinessFromRpc(data: unknown): SalvyDispatchReadiness {
  if (!data || typeof data !== "object" || Array.isArray(data)) {
    return deny(503, "salvy_dispatch_guard_unavailable");
  }
  const row = data as Record<string, unknown>;
  if (row.ready === true) return { ready: true, salvyLinked: row.salvyLinked === true };
  const code = DENIALS.includes(row.code as SalvyDispatchDenial)
    ? (row.code as SalvyDispatchDenial)
    : "salvy_activation_incomplete";
  return deny(code.endsWith("_unavailable") ? 503 : 409, code);
}

// Pre-migration fallback: the shape of the original guard, reading only the
// legacy public tables. A schema without public.salvy_numbers has no legacy link.
async function legacyReadiness(
  client: SalvyReadinessClient,
  deviceId: string,
): Promise<SalvyDispatchReadiness> {
  const number = (await client
    .from("salvy_numbers")
    .select("id, lifecycle_status")
    .eq("linked_device_id", deviceId)
    .maybeSingle()) as QueryResult<{ id: string; lifecycle_status: string }>;
  if (number.error) {
    return isMissingRelation(number.error)
      ? { ready: true, salvyLinked: false }
      : deny(503, "salvy_dispatch_guard_unavailable");
  }
  if (!number.data) return { ready: true, salvyLinked: false };
  if (number.data.lifecycle_status !== "active") return deny(409, "salvy_number_not_active");

  const sessions = (await client
    .from("channel_activation_sessions")
    .select("status, whatsapp_device_id")
    .eq("salvy_number_id", number.data.id)
    .order("created_at", { ascending: false })
    .limit(20)) as QueryResult<Array<{ status: string; whatsapp_device_id: string | null }>>;
  if (sessions.error) return deny(503, "salvy_activation_guard_unavailable");
  const relevant = (sessions.data ?? []).filter(
    (session) => !session.whatsapp_device_id || session.whatsapp_device_id === deviceId,
  );
  const hasCompleted = relevant.some((session) => session.status === "completed");
  const hasOpen = relevant.some((session) => OPEN_ACTIVATION.includes(String(session.status)));
  if (!hasCompleted || hasOpen) return deny(409, "salvy_activation_incomplete");
  return { ready: true, salvyLinked: true };
}

/**
 * A device with no Salvy link is always ready: this guard only restricts
 * Salvy-backed devices, which may send only after their WhatsApp activation was
 * confirmed by the provider. The database RPC is authoritative; the legacy
 * fallback covers a deployment whose migration has not been applied yet.
 */
export async function evaluateSalvyDeviceDispatchReadiness(
  client: SalvyReadinessClient,
  deviceId: string,
): Promise<SalvyDispatchReadiness> {
  const { data, error } = (await client.rpc("eva_salvy_device_dispatch_readiness", {
    p_device_id: deviceId,
  })) as QueryResult<unknown>;
  if (error) {
    return isMissingFunction(error)
      ? legacyReadiness(client, deviceId)
      : deny(503, "salvy_dispatch_guard_unavailable");
  }
  return readinessFromRpc(data);
}
