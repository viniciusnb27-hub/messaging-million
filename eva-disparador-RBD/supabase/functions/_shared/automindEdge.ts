// Edge wiring of the Automind warm-up (shared by automind-warmup and
// chip-pipeline): real Automind client, the chip token read on the server and
// the runtime gate. The rules and the flow live in automindWarmup.ts.
import { createServiceClient, getDeviceCredentials } from "./request-security.ts";
import { provisionRaulInstance, removeRaulInstance } from "./raulMaturador.ts";
import type { AutomindDeps, AutomindEnv } from "./automindWarmup.ts";

export function automindEnv(): AutomindEnv {
  return {
    AUTOMIND_WARMUP_ENABLED: Deno.env.get("AUTOMIND_WARMUP_ENABLED") ?? undefined,
    AUTOMIND_WARMUP_EMPRESA_ID: Deno.env.get("AUTOMIND_WARMUP_EMPRESA_ID") ?? undefined,
    AUTOMIND_WARMUP_CYCLE_ENABLED: Deno.env.get("AUTOMIND_WARMUP_CYCLE_ENABLED") ?? undefined,
    AUTOMIND_WARMUP_IDLE_HOURS: Deno.env.get("AUTOMIND_WARMUP_IDLE_HOURS") ?? undefined,
  };
}

export function automindEdgeDeps(service: ReturnType<typeof createServiceClient>): AutomindDeps {
  return {
    service,
    // The chip's own UAZAPI instance token: read here, sent only to Automind.
    loadInstanceToken: async (deviceId) =>
      (await getDeviceCredentials(service, deviceId)).instance_token ?? "",
    provision: provisionRaulInstance,
    remove: removeRaulInstance,
    timeoutMs: 15_000,
  };
}
