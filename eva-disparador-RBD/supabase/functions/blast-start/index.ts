import {
  createServiceClient,
  createUserClient,
  errorResponse,
  handlePreflight,
  HttpError,
  jsonResponse,
  logEvent,
  readValidatedJson,
  requireOwnedRecord,
  requireUser,
  z,
  fetchWithTimeout,
} from "../_shared/request-security.ts";

const schema = z.object({ campaign_id: z.string().uuid() });

Deno.serve(async (request) => {
  const preflight = handlePreflight(request);
  if (preflight) return preflight;

  try {
    const user = await requireUser(request);
    const { campaign_id } = await readValidatedJson(request, schema);
    if (Deno.env.get("OUTBOUND_MESSAGES_ENABLED") !== "true") {
      return jsonResponse(request, 423, {
        error: { code: "outbound_disabled", message: "Envio externo desabilitado neste ambiente." },
      });
    }

    const serviceClient = createServiceClient();
    await requireOwnedRecord(serviceClient, "blast_campaigns", campaign_id, user.id);

    const userClient = createUserClient(request);
    const { error: startError } = await userClient.rpc("start_blast_campaign", {
      p_campaign_id: campaign_id,
    });
    if (startError) throw startError;

    // O blast-processor aceita o service role (requireInternalOrServiceRoleRequest). Não existe
    // env com o segredo interno, então não enviamos o header; sem a chave, falha fechado.
    const serviceRoleKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")?.trim();
    if (!serviceRoleKey) {
      throw new HttpError(
        503,
        "internal_authentication_unavailable",
        "Autenticação interna indisponível.",
      );
    }

    let response: Response;
    try {
      response = await fetchWithTimeout(
        `${Deno.env.get("SUPABASE_URL")}/functions/v1/blast-processor`,
        {
          method: "POST",
          headers: {
            "Content-Type": "application/json",
            Authorization: `Bearer ${serviceRoleKey}`,
          },
          body: JSON.stringify({ campaign_id }),
        },
        30_000,
      );
    } catch (error) {
      // O processador pode ter começado mesmo sem resposta a tempo; o agendador retoma a campanha.
      if (error instanceof HttpError && error.code === "upstream_timeout") {
        logEvent("blast_start_processor_timeout", { campaign_id });
        return jsonResponse(request, 202, { accepted: true, worker_started: false });
      }
      throw error;
    }

    if (!response.ok) {
      logEvent("blast_start_processor_rejected", { status: response.status, campaign_id });
      return jsonResponse(request, 202, { accepted: true, worker_started: false });
    }

    return jsonResponse(request, 202, { accepted: true, worker_started: true });
  } catch (error) {
    logEvent("blast_start_failed", {
      error_type: error instanceof Error ? error.name : typeof error,
    });
    return errorResponse(request, error);
  }
});
