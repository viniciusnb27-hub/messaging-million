import { connectInstance, getInstanceStatus, ProviderError } from "../_shared/whatsappProvider.ts";
import {
  createServiceClient,
  getDeviceCredentials,
  requireInternalOrServiceRoleRequest,
} from "../_shared/request-security.ts";
import {
  finishReconnectAttempt,
  listReconnectCandidates,
  type ReconnectCandidate,
  SalvyStoreError,
  takeReconnectLease,
} from "../_shared/salvy-private-store.ts";

function json(status: number, body: unknown): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { "content-type": "application/json; charset=utf-8" },
  });
}

// The Salvy tenant control (provider client enabled, kill switch released)
// comes with the candidate row; the external-effect guard stays per tenant.
async function effectAllowed(
  service: ReturnType<typeof createServiceClient>,
  allocation: ReconnectCandidate,
) {
  const [{ data: mode, error: modeError }, { data: allowed, error: allowedError }] =
    await Promise.all([
      service.rpc("eva_external_effect_mode", { p_effect: "salvy" }),
      service.rpc("eva_external_effect_allowed", {
        p_effect: "salvy",
        p_empresa_id: allocation.empresa_id,
      }),
    ]);
  if (modeError || allowedError) throw new Error("external_effect_guard_unavailable");
  if (!["allowlist", "enabled"].includes(String(mode)) || allowed !== true) return false;
  return allocation.salvy_tenant_enabled === true;
}

// Provider evidence (connected with the allocated number) completes an open
// activation; a failure here only leaves the device out of rotation.
async function confirmActivation(
  service: ReturnType<typeof createServiceClient>,
  deviceId: string,
  connectedPhone: string | undefined,
) {
  await service.rpc("eva_salvy_activation_confirm_connected", {
    p_device_id: deviceId,
    p_connected_phone: connectedPhone ?? null,
  });
}

async function runAttempt(
  service: ReturnType<typeof createServiceClient>,
  allocation: ReconnectCandidate & { device_id: string },
): Promise<"succeeded" | "requires_operator" | "skipped"> {
  const e164 = allocation.inventory_e164;
  if (allocation.inventory_lifecycle_status !== "active" || !e164) return "skipped";
  const inventory = { e164 };

  const { data: device, error: deviceError } = await service
    .from("devices")
    .select(
      "id, provider, instance_name, status, phone_number, provider_state, failure_streak, circuit_open_until",
    )
    .eq("id", allocation.device_id)
    .maybeSingle();
  if (deviceError || !device || !["uazapi", "evolution"].includes(String(device.provider)))
    return "skipped";
  if (
    device.status === "connected" ||
    Number(device.failure_streak ?? 0) >= 3 ||
    (device.circuit_open_until && new Date(device.circuit_open_until) > new Date())
  )
    return "skipped";

  if (!(await takeReconnectLease(service, allocation.id, allocation.device_id))) return "skipped";

  const attempt = async () => {
    const credentials = await getDeviceCredentials(service, device.id);
    const activeDevice = { ...device, ...credentials };
    try {
      const current = await getInstanceStatus(activeDevice);
      if (current.status === "connected") {
        await service
          .from("devices")
          .update({
            status: "connected",
            phone_number: current.phone_number ?? inventory.e164,
            pair_code: null,
            qr_code: null,
            last_connected_at: new Date().toISOString(),
            last_health_check_at: new Date().toISOString(),
            provider_state: "connected",
            failure_streak: 0,
            circuit_open_until: null,
          })
          .eq("id", device.id);
        await confirmActivation(service, device.id, current.phone_number);
        return "succeeded" as const;
      }

      const connected = await connectInstance(activeDevice, inventory.e164);
      await service
        .from("devices")
        .update({
          status: connected.status,
          phone_number: connected.phone_number ?? inventory.e164,
          pair_code: connected.pair_code ?? null,
          qr_code: connected.qr_code ?? null,
          last_health_check_at: new Date().toISOString(),
          provider_state: connected.status,
        })
        .eq("id", device.id);
      if (connected.status === "connected") {
        await confirmActivation(service, device.id, connected.phone_number);
      }
      return connected.status === "connected"
        ? ("succeeded" as const)
        : ("requires_operator" as const);
    } catch (error) {
      const code = error instanceof ProviderError ? error.code : "provider_reconnect_failed";
      await service
        .from("devices")
        .update({
          status: "error",
          last_error_code: code,
          failure_streak: Number(device.failure_streak ?? 0) + 1,
        })
        .eq("id", device.id);
      return "requires_operator" as const;
    }
  };

  const result = await attempt();
  if (!(await finishReconnectAttempt(service, allocation.id, allocation.device_id, result)))
    console.error("salvy_reconnect_finish_failed");
  return result;
}

Deno.serve(async (request) => {
  try {
    if (request.method !== "POST") return json(405, { ok: false, error: "method_not_allowed" });
    await requireInternalOrServiceRoleRequest(request);
    if (Deno.env.get("SALVY_AUTOMATIC_RECONNECT_ENABLED") !== "true")
      return json(200, { ok: true, skipped: "automatic_reconnect_disabled", attempted: 0 });

    const service = createServiceClient();
    let allocations: ReconnectCandidate[];
    try {
      allocations = await listReconnectCandidates(service);
    } catch (error) {
      if (error instanceof SalvyStoreError)
        return json(error.status, { ok: false, error: error.code });
      throw error;
    }

    let attempted = 0;
    let succeeded = 0;
    let requiresOperator = 0;
    for (const allocation of allocations) {
      const deviceId = allocation.device_id;
      if (!deviceId || !(await effectAllowed(service, allocation))) continue;
      const result = await runAttempt(service, { ...allocation, device_id: deviceId });
      if (result === "skipped") continue;
      attempted += 1;
      if (result === "succeeded") succeeded += 1;
      if (result === "requires_operator") requiresOperator += 1;
    }
    return json(200, { ok: true, attempted, succeeded, requiresOperator });
  } catch (error) {
    return json(500, {
      ok: false,
      error: error instanceof Error ? error.message : "salvy_reconnect_failed",
    });
  }
});
