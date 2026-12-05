import {
  HttpError,
  createServiceClient,
  requireInternalRequest,
} from "../_shared/request-security.ts";
import { runNfseWorker } from "../_shared/nfse-worker.ts";

const json = (status: number, body: Record<string, unknown>) =>
  new Response(JSON.stringify(body), {
    status,
    headers: { "content-type": "application/json", "cache-control": "no-store" },
  });

// Só o agendador interno chama (x-eva-internal-secret). Não aceita corpo nem escopo do
// chamador. Fica desligado sem EVA_NFSE_WORKER_ENABLED=true e sem o segredo BRASILNFE_TOKEN,
// e a flag eva.nfse_emission do banco também precisa estar ligada. O token só é lido do
// ambiente da Edge, aqui dentro; nunca é gravado, devolvido nem logado.
Deno.serve(async (request) => {
  if (request.method !== "POST") return json(405, { error: "method_not_allowed" });
  try {
    await requireInternalRequest(request);
  } catch (error) {
    if (error instanceof HttpError) return json(error.status, { error: error.code });
    return json(503, { error: "internal_authentication_unavailable" });
  }
  try {
    const receipt = await runNfseWorker({
      service: createServiceClient(),
      env: (name) => Deno.env.get(name),
    });
    return json(200, receipt);
  } catch {
    return json(503, { error: "nfse_worker_unavailable" });
  }
});
