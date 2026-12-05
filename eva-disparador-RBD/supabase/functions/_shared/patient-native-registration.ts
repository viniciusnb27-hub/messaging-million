import { createServiceClient, requireInternalOrServiceRoleRequest } from "./request-security.ts";

const NATIVE_MODE_HEADER = "x-eva-patient-native-registration";
const SHA256_HEX = /^[0-9a-f]{64}$/;
const UUID = /^[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}$/i;

/**
 * The native registration branch is server-to-server only. Requests without
 * the marker retain the established legacy registration behavior unchanged.
 */
export async function requireNativePatientRegistration(request: Request): Promise<boolean> {
  const mode = request.headers.get(NATIVE_MODE_HEADER);
  if (mode === null) return false;
  if (mode !== "true" || Deno.env.get("EVA_PATIENT_AUTH_ENABLED") !== "true")
    throw new Error("native_patient_registration_unavailable");
  await requireInternalOrServiceRoleRequest(request);
  return true;
}

export function validRegistrationDigest(value: unknown): value is string {
  return typeof value === "string" && SHA256_HEX.test(value);
}

export function validRegistrationUuid(value: unknown): value is string {
  return typeof value === "string" && UUID.test(value);
}

export function validNativeLease(value: unknown): value is string {
  return validRegistrationUuid(value);
}

export function validUnlockUntil(value: unknown, now = Date.now()): value is string {
  if (typeof value !== "string") return false;
  const timestamp = Date.parse(value);
  const remaining = timestamp - now;
  return Number.isFinite(timestamp) && remaining > 0 && remaining <= 20 * 60 * 1_000;
}

/** Refusal reasons of registration_reserve that mean "this data already has an account". */
export function existingAccountRefusal(reason: unknown): boolean {
  return reason === "phone_has_account" || reason === "cpf_has_account";
}

/**
 * Keeps the reason of a refused sign-up step in the database
 * (private.eva_patient_registration_attempts, 20261024270700): step, reason
 * code and time only, never request data. Best effort and off the answer
 * path: the refusal answer neither waits for nor fails on it.
 */
export function recordRegistrationAttempt(step: "start" | "complete", reason: string): void {
  const code = /^[a-z0-9_]{2,64}$/.test(reason) ? reason : "unclassified";
  const task = Promise.resolve()
    .then(async () => {
      const { error } = await createServiceClient().rpc("eva_patient_auth_command", {
        p_action: "registration_attempt_log",
        p_payload: { step, reason: code },
      });
      if (error) console.log(JSON.stringify({ event: "patient_registration_attempt_unsaved" }));
    })
    .catch(() => undefined);
  const runtime = (globalThis as { EdgeRuntime?: { waitUntil: (task: Promise<unknown>) => void } })
    .EdgeRuntime;
  try {
    runtime?.waitUntil?.(task);
  } catch {
    // The task already runs; waitUntil only keeps the runtime alive for it.
  }
}
