let enabled = false;
let generation = 0;
const pending = new Set<AbortController>();

// These routes chain several server calls (Auth, database, Edge) and spend
// a one-time code or rotate the PIN. On slow 3G the server can answer after
// 35 s; giving up earlier lost the session cookie and burned the code.
const LONG_PATHS = new Set([
  "/registration/complete",
  "/otp/verify",
  "/phone/verify",
  "/phone-change/verify",
  "/pin",
  "/pin/login",
  "/unlock",
]);

export function isPatientBffEnabled() {
  return enabled;
}
export function setPatientBffEnabled(value: boolean) {
  enabled = value;
}
export function invalidatePatientRequests() {
  generation += 1;
  for (const controller of pending) controller.abort();
  pending.clear();
}

export async function patientAuthRequest<T = Record<string, unknown>>(
  path: string,
  body?: unknown,
): Promise<T> {
  const current = generation;
  const controller = new AbortController();
  const deadline = setTimeout(() => controller.abort(), LONG_PATHS.has(path) ? 75_000 : 35_000);
  pending.add(controller);
  try {
    let response: Response;
    let result: { error?: unknown };
    try {
      response = await fetch(`/api/patient-auth${path}`, {
        method: body === undefined ? "GET" : "POST",
        credentials: "same-origin",
        cache: "no-store",
        headers: body === undefined ? {} : { "content-type": "application/json" },
        ...(body === undefined ? {} : { body: JSON.stringify(body) }),
        signal: controller.signal,
      });
      result = await response.json();
    } catch {
      // No connection, the 35 s deadline, or a proxy page instead of JSON:
      // the screens show "sistema instável" instead of "confira os dados".
      if (current !== generation) throw new Error("patient_request_cancelled");
      throw new Error("patient_auth_unavailable");
    }
    if (current !== generation) throw new Error("patient_request_cancelled");
    if (!response.ok) {
      if (response.status === 401 && path === "/proxy")
        window.dispatchEvent(new Event("eva-patient-session-expired"));
      throw new Error(typeof result.error === "string" ? result.error : "patient_request_failed");
    }
    return result as T;
  } finally {
    clearTimeout(deadline);
    pending.delete(controller);
  }
}

export async function patientDataRequest<T>(
  kind: "rpc" | "function",
  name: string,
  args: Record<string, unknown>,
) {
  const result = await patientAuthRequest<{ data: T }>("/proxy", { kind, name, args });
  return result.data;
}
