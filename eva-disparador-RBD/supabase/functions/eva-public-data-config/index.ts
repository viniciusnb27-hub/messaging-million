import {
  createServiceClient,
  createUserClient,
  errorResponse,
  handlePreflight,
  HttpError,
  jsonResponse,
  readValidatedJson,
  requirePost,
  requireUser,
  z,
} from "../_shared/request-security.ts";

const inputSchema = z.object({
  empresa_id: z.string().uuid(),
  action: z.enum(["read", "update"]),
  config: z
    .object({
      mode: z.enum(["LIVE_READ", "CACHE_ONLY", "DISABLED", "FIXTURE_ONLY"]).optional(),
      timeout_ms: z.number().int().min(100).max(30_000).optional(),
      max_retries: z.number().int().min(0).max(5).optional(),
      circuit_failure_threshold: z.number().int().min(1).max(20).optional(),
      circuit_cooldown_seconds: z.number().int().min(1).max(3600).optional(),
      stale_cache_allowed: z.boolean().optional(),
      kill_switch_reason: z.string().trim().max(500).nullable().optional(),
    })
    .optional(),
});

const defaults = {
  provider_id: "BRASILAPI",
  mode: "LIVE_READ",
  timeout_ms: 8000,
  max_retries: 2,
  circuit_failure_threshold: 3,
  circuit_cooldown_seconds: 30,
  stale_cache_allowed: true,
  kill_switch_reason: null,
};

async function assertConfigurationAccess(request: Request, empresaId: string) {
  const userClient = createUserClient(request);
  const { data, error } = await userClient.rpc("eva_product_configuration_authorize_read", {
    p_empresa_id: empresaId,
    p_surface: "integrations",
  });
  // PostgREST returns a JSON boolean, but some Edge runtime/client combinations
  // deserialize a scalar RPC response as its string representation. Both values
  // mean the authorization function explicitly approved the request.
  if (error || (data !== true && data !== "true"))
    throw new HttpError(403, "forbidden", "Acesso à integração não autorizado.");
}

Deno.serve(async (request) => {
  const preflight = handlePreflight(request);
  if (preflight) return preflight;
  try {
    requirePost(request);
    const user = await requireUser(request);
    const input = await readValidatedJson(request, inputSchema);
    await assertConfigurationAccess(request, input.empresa_id);
    // The settings live in the private schema, which PostgREST does not expose:
    // service-role RPCs read and upsert them by (provider_id, empresa_id).
    const db = createServiceClient();
    const { data: current, error: readError } = await db.rpc(
      "eva_public_data_provider_config_read",
      { p_empresa_id: input.empresa_id },
    );
    if (readError)
      throw new HttpError(
        503,
        "integration_config_unavailable",
        "Não foi possível carregar os ajustes da integração.",
      );
    if (input.action === "update") {
      const { data: updated, error: updateError } = await db.rpc(
        "eva_public_data_provider_config_save",
        {
          p_empresa_id: input.empresa_id,
          p_config: { ...defaults, ...(input.config ?? {}) },
          p_updated_by: user.id,
        },
      );
      if (updateError || !updated)
        throw new HttpError(
          503,
          "integration_config_update_failed",
          "Não foi possível salvar os ajustes da integração.",
        );
      return jsonResponse(request, 200, { config: updated, updated: true });
    }
    return jsonResponse(request, 200, {
      config: { ...defaults, ...(current ?? {}) },
      updated: false,
    });
  } catch (error) {
    return errorResponse(request, error);
  }
});
