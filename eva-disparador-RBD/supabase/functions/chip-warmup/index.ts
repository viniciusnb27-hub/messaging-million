import {
  errorResponse,
  handlePreflight,
  jsonResponse,
  readValidatedJson,
  requirePost,
  requireUser,
  z,
} from "../_shared/request-security.ts";

// This endpoint deliberately retains its name for authenticated clients while
// the legacy warmup record is reconciled to EVA's device authority.  It is not
// a provider adapter: the browser never submits a URL/token and no fetch is
// reachable from this function.  A future live operation must be introduced as
// a separately reviewed Command Bus + Policy + Event Ledger command.
const requestSchema = z.object({
  action: z.enum(["connect", "disconnect", "reconnect"]),
});

Deno.serve(async (request) => {
  const preflight = handlePreflight(request);
  if (preflight) return preflight;

  try {
    requirePost(request);
    await requireUser(request);
    await readValidatedJson(request, requestSchema);

    return jsonResponse(request, 423, {
      error: {
        code: "external_effects_off",
        message:
          "Aquecimento externo permanece bloqueado. A EVA registrou o inventário, mas não executa provider nem libera campanhas por esta rota.",
      },
    });
  } catch (error) {
    return errorResponse(request, error);
  }
});
