import { readClinicCatalog } from "../_shared/clinic-catalog-handler.ts";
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

const schema = z
  .object({
    empresa_id: z.string().uuid(),
    product_id: z.string().uuid(),
    beneficiary_client_id: z.string().uuid().nullable().optional(),
    action: z.enum(["specialties", "business_days", "available_times", "doctors"]),
    specialty: z.string().trim().min(1).max(64).optional(),
    date: z
      .string()
      .regex(/^\d{4}-\d{2}-\d{2}$/)
      .optional(),
    time: z
      .string()
      .regex(/^([01]\d|2[0-3]):[0-5]\d$/)
      .optional(),
  })
  .strict();

Deno.serve(async (request) => {
  const preflight = handlePreflight(request);
  if (preflight) return preflight;
  try {
    requirePost(request);
    await requireUser(request);
    const input = await readValidatedJson(request, schema);
    const userClient = createUserClient(request);
    const service = createServiceClient();
    const output = await readClinicCatalog(input, {
      snapshot: async (value) => {
        const { data, error } = await userClient.rpc("eva_client_health_snapshot", {
          p_empresa_id: value.empresa_id,
          p_product_id: value.product_id,
          p_beneficiary_client_id: value.beneficiary_client_id ?? null,
        });
        if (error)
          throw new HttpError(403, "clinic_catalog_forbidden", "Catálogo clínico não autorizado.");
        return data as Record<string, unknown> | null;
      },
      provider: async (value) => {
        // The authenticated snapshot above authorizes this exact tuple. The
        // config table is intentionally staff-only under RLS, so read only the
        // selected provider record through the server credential.
        const { data, error } = await service
          .from("eva_clinic_product_config")
          .select("provider_key,enabled,default_agent_id,base_url")
          .eq("empresa_id", value.empresa_id)
          .eq("product_id", value.product_id)
          .eq("provider_key", "MOBIMEDICAL")
          .maybeSingle();
        if (error)
          throw new HttpError(409, "clinic_provider_not_ready", "Catálogo clínico indisponível.");
        return data;
      },
      agentAllowed: async (empresaId, agentId) => {
        // Authorization has already proved the beneficiary and selected config.
        // Patients need not have access to administrative agent rows.
        const { data, error } = await service
          .from("agents")
          .select("id")
          .eq("id", agentId)
          .eq("empresa_id", empresaId)
          .maybeSingle();
        if (error) return false;
        return Boolean(data?.id);
      },
    });
    return jsonResponse(request, 200, { ok: true, ...output });
  } catch (error) {
    return errorResponse(request, error);
  }
});
