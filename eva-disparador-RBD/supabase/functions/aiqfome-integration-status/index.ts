import {
  createUserClient,
  errorResponse,
  handlePreflight,
  jsonResponse,
  requirePost,
  requireUser,
  HttpError,
  readValidatedJson,
  z,
} from "../_shared/request-security.ts";

const schema = z.discriminatedUnion("action", [
  z.object({ action: z.literal("status") }).strict(),
  z
    .object({
      action: z.literal("history"),
      base_key: z.string().trim().min(2).max(100),
      record_ref: z.string().trim().min(1).max(320),
    })
    .strict(),
]);

Deno.serve(async (request) => {
  const preflight = handlePreflight(request);
  if (preflight) return preflight;
  try {
    requirePost(request);
    await requireUser(request);
    const input = await readValidatedJson(request, schema);
    if (input.action === "history") {
      const { data, error } = await createUserClient(request).rpc(
        "eva_aiqfome_enrichment_history",
        { p_base_key: input.base_key, p_record_ref: input.record_ref },
      );
      if (error || !data)
        throw new HttpError(
          403,
          "aiqfome_history_denied",
          "Histórico não autorizado ou indisponível.",
        );
      return jsonResponse(request, 200, data as Record<string, unknown>);
    }
    const { data, error } = await createUserClient(request).rpc("eva_aiqfome_integration_snapshot");
    if (error || !data)
      throw new HttpError(
        403,
        "aiqfome_integration_denied",
        "A leitura desta integração exige acesso C-Level autorizado.",
      );
    const encoder = new TextEncoder();
    const enabled = (kind: string, ack: string) => {
      const secret = Deno.env.get(`AIQFOME_${kind}_SECRET`)?.trim() ?? "";
      const secretBytes = encoder.encode(secret).byteLength;
      return (
        Deno.env.get(`AIQFOME_${kind}_ENABLED`) === "true" &&
        Deno.env.get(`AIQFOME_${kind}_ACK`) === ack &&
        secretBytes >= 32 &&
        secretBytes <= 4096
      );
    };
    return jsonResponse(request, 200, {
      ...(data as Record<string, unknown>),
      catalogIngestEnabled: enabled("CATALOG_SYNC", "CLINIC_FINALIZED"),
      enrichmentIngestEnabled: enabled("BASE_ENRICHMENT", "ADDITIVE_BASE_CONFIRMED"),
      collectionWorkerState: "NOT_OBSERVED",
      externalEffects: false,
    });
  } catch (error) {
    return errorResponse(request, error);
  }
});
