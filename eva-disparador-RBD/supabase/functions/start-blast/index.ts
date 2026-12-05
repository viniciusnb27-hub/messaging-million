import { serve } from "https://deno.land/std@0.168.0/http/server.ts";
import {
  createUserClient,
  errorResponse,
  handlePreflight,
  HttpError,
  jsonResponse,
  readValidatedJson,
  requireUser,
  z,
} from "../_shared/request-security.ts";

const inputSchema = z.object({ campaign_id: z.string().uuid() });

function classifyCampaignStartError(error: unknown): unknown {
  const message = error instanceof Error ? error.message : "";

  if (message.includes("Campaign approval is required")) {
    return new HttpError(
      409,
      "campaign_approval_required",
      "A campanha precisa estar aprovada antes de iniciar.",
    );
  }
  if (message.includes("Campaign not found")) {
    return new HttpError(404, "campaign_not_found", "Campanha não encontrada para este usuário.");
  }
  if (message.includes("whatsapp destination allowlist rejected campaign")) {
    return new HttpError(
      409,
      "whatsapp_destination_allowlist_required",
      "Os destinos desta campanha ainda não estão autorizados para o teste controlado.",
    );
  }
  if (message.includes("dispatch is disabled")) {
    return new HttpError(
      409,
      "whatsapp_dispatch_disabled",
      "O envio controlado de WhatsApp ainda não está habilitado.",
    );
  }

  return error;
}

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
      .rpc("start_blast_campaign", { p_campaign_id: input.campaign_id })
      .single();
    if (error) throw error;
    return jsonResponse(request, 200, { campaign: data });
  } catch (error) {
    return errorResponse(request, classifyCampaignStartError(error));
  }
});
