import { serve } from "https://deno.land/std@0.168.0/http/server.ts";
import {
  createUserClient,
  errorResponse,
  handlePreflight,
  jsonResponse,
  readValidatedJson,
  requireUser,
  z,
} from "../_shared/request-security.ts";

const inputSchema = z.object({
  contact_id: z.string().uuid(),
  resolution: z.enum(["mark_sent", "retry", "cancel"]),
});

serve(async (request) => {
  const preflight = handlePreflight(request);
  if (preflight) return preflight;
  if (request.method !== "POST") {
    return jsonResponse(request, 405, { error: { code: "method_not_allowed" } });
  }

  try {
    await requireUser(request);
    const input = await readValidatedJson(request, inputSchema);
    const userClient = createUserClient(request);
    const { data, error } = await userClient
      .rpc("resolve_blast_contact", {
        p_contact_id: input.contact_id,
        p_resolution: input.resolution,
      })
      .single();
    if (error) throw error;
    return jsonResponse(request, 200, { contact: data });
  } catch (error) {
    return errorResponse(request, error);
  }
});
