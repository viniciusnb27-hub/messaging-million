import { serve } from "https://deno.land/std@0.168.0/http/server.ts";
import { getInstanceStatus, ProviderError } from "../_shared/whatsappProvider.ts";
import {
  createServiceClient,
  errorResponse,
  handlePreflight,
  HttpError,
  jsonResponse,
  readValidatedJson,
  requireDeviceEmpresaAccess,
  z,
} from "../_shared/request-security.ts";

const inputSchema = z.object({ device_id: z.string().uuid() });

serve(async (request) => {
  const preflight = handlePreflight(request);
  if (preflight) return preflight;
  if (request.method !== "POST") {
    return jsonResponse(request, 405, { error: { code: "method_not_allowed" } });
  }

  try {
    const input = await readValidatedJson(request, inputSchema);
    const client = createServiceClient();
    await requireDeviceEmpresaAccess(request, input.device_id);

    const [{ data: device, error: deviceError }, { data: credential, error: credentialError }] =
      await Promise.all([
        client
          .from("devices")
          .select("id, user_id, provider, instance_name, status")
          .eq("id", input.device_id)
          .single(),
        client
          .rpc("get_device_credentials_for_service", { p_device_id: input.device_id })
          .maybeSingle(),
      ]);
    if (deviceError || !device)
      throw new HttpError(404, "not_found", "Dispositivo não encontrado.");
    const credentialRow = credential as {
      api_url: string | null;
      api_token: string | null;
      admin_token: string | null;
      instance_token: string | null;
    } | null;
    if (credentialError || !credentialRow?.api_url) {
      throw new HttpError(
        409,
        "missing_credentials",
        "As credenciais privadas do dispositivo não estão completas.",
      );
    }

    const activeDevice = {
      provider: device.provider,
      instance_name: device.instance_name,
      api_url: credentialRow.api_url,
      api_token: credentialRow.api_token,
      admin_token: credentialRow.admin_token,
      instance_token: credentialRow.instance_token,
    };
    const startedAt = performance.now();
    const checkedAt = new Date().toISOString();

    try {
      const result = await getInstanceStatus(activeDevice);
      const latencyMs = Math.round(performance.now() - startedAt);
      await client.rpc("record_device_health", {
        p_device_id: device.id,
        p_healthy: result.diagnostic.canSend,
        p_provider_state: result.diagnostic.providerStatus ?? result.diagnostic.state,
        p_error_code: result.diagnostic.canSend ? null : result.diagnostic.category,
        p_circuit_seconds: result.diagnostic.canSend ? 0 : 60,
      });
      return jsonResponse(request, 200, {
        diagnostic: {
          provider: device.provider,
          version: null,
          state: result.diagnostic.state,
          category: result.diagnostic.category,
          can_send: result.diagnostic.canSend,
          provider_status: result.diagnostic.providerStatus,
          message: result.diagnostic.message,
          latency_ms: latencyMs,
          checked_at: checkedAt,
        },
      });
    } catch (error) {
      const providerError = error instanceof ProviderError ? error : null;
      const category = providerError?.category ?? "unknown";
      await client.rpc("record_device_health", {
        p_device_id: device.id,
        p_healthy: false,
        p_provider_state: providerError?.providerStatus ?? "error",
        p_error_code: providerError?.code ?? category,
        p_circuit_seconds: category === "rate_limit" ? 300 : 60,
      });
      return jsonResponse(request, 200, {
        diagnostic: {
          provider: device.provider,
          version: null,
          state: category === "disconnected" ? "disconnected" : "error",
          category,
          can_send: false,
          provider_status: providerError?.providerStatus ?? null,
          message: providerError?.message ?? "Não foi possível consultar o provider.",
          latency_ms: Math.round(performance.now() - startedAt),
          checked_at: checkedAt,
        },
      });
    }
  } catch (error) {
    return errorResponse(request, error);
  }
});
