import { createClient } from "https://esm.sh/@supabase/supabase-js@2.49.4";
import { evaluateSalvyActivationRuntimeGate } from "../_shared/salvyActivationCommand.ts";

class HttpError extends Error {
  constructor(
    readonly status: number,
    readonly code: string,
    message: string,
  ) {
    super(message);
  }
}

function json(status: number, body: unknown): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { "content-type": "application/json; charset=utf-8" },
  });
}

function requireUuid(value: unknown, name: string): string {
  const text = typeof value === "string" ? value.trim() : "";
  if (!/^[0-9a-f]{8}-[0-9a-f]{4}-[1-5][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i.test(text)) {
    throw new HttpError(400, "invalid_request", `${name} inválido.`);
  }
  return text;
}

Deno.serve(async (request) => {
  try {
    if (request.method !== "POST")
      throw new HttpError(405, "method_not_allowed", "Método não permitido.");

    const authorization = request.headers.get("authorization")?.trim();
    if (!authorization) throw new HttpError(401, "unauthorized", "Autenticação obrigatória.");
    const url = Deno.env.get("SUPABASE_URL")?.trim();
    const anonKey = Deno.env.get("SUPABASE_ANON_KEY")?.trim();
    if (!url || !anonKey)
      throw new HttpError(503, "configuration_unavailable", "Configuração indisponível.");

    const userClient = createClient(url, anonKey, {
      global: { headers: { Authorization: authorization } },
    });
    const { data: auth, error: authError } = await userClient.auth.getUser();
    if (authError || !auth.user) throw new HttpError(401, "unauthorized", "Autenticação inválida.");

    const gate = evaluateSalvyActivationRuntimeGate({
      EXTERNAL_EFFECTS: Deno.env.get("EXTERNAL_EFFECTS"),
      EVA_EXTERNAL_EFFECTS: Deno.env.get("EVA_EXTERNAL_EFFECTS"),
    });
    if (!gate.allowed) {
      return json(423, {
        ok: false,
        error: gate.code,
        externalEffects: false,
        providerNetworkAttempted: false,
      });
    }

    const body = await request.json().catch(() => ({}));
    const params = {
      p_inventory_item_id: requireUuid(body.inventoryItemId, "inventoryItemId"),
      p_empresa_id: requireUuid(body.empresaId, "empresaId"),
      p_product_id: requireUuid(body.productId, "productId"),
      p_device_id: requireUuid(body.deviceId, "deviceId"),
      p_target_provider: body.targetProvider,
      p_idempotency_key: typeof body.idempotencyKey === "string" ? body.idempotencyKey.trim() : "",
      p_reason: typeof body.reason === "string" ? body.reason.trim() : "",
    };
    if (!params.p_idempotency_key || !params.p_reason) {
      throw new HttpError(400, "invalid_request", "idempotencyKey e reason são obrigatórios.");
    }

    // This RPC uses the caller JWT. No browser receives, stores, or can infer a
    // service-role credential. It contains no fetch/provider adapter.
    const { data, error } = await userClient.rpc("eva_salvy_activation_start", params);
    if (error)
      throw new HttpError(
        error.code === "42501" ? 403 : 409,
        "activation_rejected",
        "Ativação não autorizada.",
      );
    return json(202, {
      ok: true,
      ...data,
      externalEffects: false,
      providerNetworkAttempted: false,
    });
  } catch (error) {
    const known = error instanceof HttpError;
    return json(known ? error.status : 500, {
      ok: false,
      error: known ? error.code : "internal_error",
      externalEffects: false,
      providerNetworkAttempted: false,
    });
  }
});
