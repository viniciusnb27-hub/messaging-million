import {
  HttpError,
  createServiceClient,
  requireInternalRequest,
} from "../_shared/request-security.ts";
import { eventInboxWorkerFlags, runEventInboxWorker } from "../_shared/event-inbox-worker.ts";

const json = (status: number, body: Record<string, unknown>) =>
  new Response(JSON.stringify(body), {
    status,
    headers: { "content-type": "application/json", "cache-control": "no-store" },
  });

// Só o agendador interno chama (x-eva-internal-secret). Não aceita corpo nem escopo do
// chamador e não fala com provedor: só RPCs de banco, cada uma atrás da própria flag.
// O worker da MobiMedical (asaas-payment-inbox-worker) continua igual e separado.
Deno.serve(async (request) => {
  if (request.method !== "POST") return json(405, { error: "method_not_allowed" });
  try {
    await requireInternalRequest(request);
  } catch (error) {
    if (error instanceof HttpError) return json(error.status, { error: error.code });
    return json(503, { error: "internal_authentication_unavailable" });
  }
  try {
    const receipt = await runEventInboxWorker(
      createServiceClient(),
      eventInboxWorkerFlags(Deno.env.toObject()),
    );
    return json(200, receipt);
  } catch {
    return json(503, { error: "event_inbox_worker_unavailable" });
  }
});
